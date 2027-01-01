import CryptoKit
import Foundation

/// The stored form of the index.
extension ArchiveMetadataIndex {
    // MARK: - v2 binary format
    //
    // "LPMI", version 2, then varint-framed: context, folder binding, the
    // writer's folder path (for rebasing after a remount), volume table
    // (root, optional UUID, device), string table, Double bit-pattern table,
    // entry count and entries sorted by path bytes. Each entry front-codes its
    // path, delta-codes its inode and ctime/birth seconds against mtime, and
    // references tables for volumes, strings and Doubles. A SHA-256 of all
    // preceding bytes ends the file. Nothing here is a decision or lineage.

    private struct VolumeKey: Hashable {
        let root: String
        let uuid: String?
        let device: UInt64
    }

    private static func strings(of metadata: Metadata) -> [String] {
        [metadata.camera, metadata.lens, metadata.film, metadata.videoCodec, metadata.audioCodec,
         metadata.capture?.subsecondDigits, metadata.capture?.utcOffset].compactMap { $0 }
    }

    private static func doubles(of metadata: Metadata) -> [Double] {
        [metadata.aperture, metadata.shutter, metadata.iso, metadata.duration, metadata.width,
         metadata.height, metadata.frameRate, metadata.latitude, metadata.longitude].compactMap { $0 }
    }

    /// Conservative upper bound for one entry, excluding first table use.
    private static func cost(of entry: Entry) -> Int? {
        guard entry.path.utf8.allSatisfy({ $0 < 128 }),
              doubles(of: entry.metadata).allSatisfy(\.isFinite) else { return nil }
        if let capture = entry.metadata.capture {
            guard Capture.sources.contains(capture.source),
                  capture.date.timeIntervalSinceReferenceDate.isFinite else { return nil }
        }
        return fixedEntryCost + entry.path.utf8.count + (entry.metadata.capture?.rawDateTime?.utf8.count ?? 0)
            + strings(of: entry.metadata).reduce(0) { $0 + $1.utf8.count }
    }

    /// Keeps the first encodable candidates in scan order up to the entry cap,
    /// then writes them sorted by path. Byte accounting is exact: each entry is
    /// admitted only while its worst case still fits the snapshot cap.
    /// `folderBinding` defaults to `folderPath` for path-bound callers.
    static func encode(_ candidates: [Entry], context: String, folderPath: String, folderBinding: String? = nil,
                       isCancelled: @Sendable () -> Bool = { false }) -> Data? {
        var selected: [Entry] = []
        selected.reserveCapacity(min(candidates.count, maximumEntries))
        for entry in candidates {
            if isCancelled() { return nil }
            guard selected.count < maximumEntries else { break }
            guard let cost = cost(of: entry), cost <= maximumEntryBytes else { continue }
            selected.append(entry)
        }
        // Percent-encoded ASCII paths: String order equals byte order.
        selected.sort { $0.path < $1.path }
        for index in selected.indices.dropFirst() where selected[index - 1].path == selected[index].path {
            return nil // Callers deduplicate; never write an ambiguous snapshot.
        }
        var stringIndex: [String: Int] = [:], stringTable = BinarySnapshot.Writer()
        var doubleIndex: [UInt64: Int] = [:], doubleTable = BinarySnapshot.Writer()
        var volumeIndex: [VolumeKey: Int] = [:], volumeTable = BinarySnapshot.Writer()
        var body = BinarySnapshot.Writer()
        body.bytes.reserveCapacity(min(selected.count * 96, maximumSnapshotBytes))
        var header = BinarySnapshot.Writer()
        header.bytes.append(contentsOf: magic)
        header.bytes.append(formatVersion)
        header.string(context)
        header.string(folderBinding ?? folderPath)
        header.string(folderPath)
        // Five table/entry count varints are at most 10 bytes each.
        let fixed = header.bytes.count + 5 * 10 + BinarySnapshot.digestBytes
        var written = 0
        var previousPath: [UInt8] = []
        var previousRaw: [UInt8] = []
        var previousFile: UInt64 = 0
        func stringReference(_ value: String?) {
            guard let value else { return }
            if let index = stringIndex[value] { body.count(index); return }
            stringIndex[value] = stringIndex.count
            stringTable.string(value)
            body.count(stringIndex.count - 1)
        }
        func doubleReference(_ value: Double?) {
            guard let value else { return }
            if let index = doubleIndex[value.bitPattern] { body.count(index); return }
            doubleIndex[value.bitPattern] = doubleIndex.count
            doubleTable.littleEndian(value.bitPattern)
            body.count(doubleIndex.count - 1)
        }
        for entry in selected {
            if written % 1_024 == 0 && isCancelled() { return nil }
            let identity = entry.identity
            let volume = VolumeKey(root: identity.volumeRootPath, uuid: identity.volumeUUIDString,
                                   device: identity.systemNumber)
            // Worst case: fixed fields, full path, every string/Double new.
            let entryCost: Int = cost(of: entry) ?? maximumEntryBytes
            let tableCost: Int = strings(of: entry.metadata).reduce(0) { $0 + 10 + $1.utf8.count }
            let volumeCost: Int = 32 + volume.root.utf8.count + (volume.uuid?.utf8.count ?? 0)
            let worstCase: Int = entryCost + 8 * 10 + 7 * 8 + tableCost + volumeCost
            let tables: Int = stringTable.bytes.count + doubleTable.bytes.count + volumeTable.bytes.count
            let used: Int = fixed + tables + body.bytes.count
            guard used + worstCase <= maximumSnapshotBytes else { break }
            written += 1
            body.frontCoded(Array(entry.path.utf8), after: &previousPath)
            if let index = volumeIndex[volume] {
                body.count(index)
            } else {
                volumeIndex[volume] = volumeIndex.count
                volumeTable.string(volume.root)
                volumeTable.bytes.append(volume.uuid == nil ? 0 : 1)
                if let uuid = volume.uuid { volumeTable.string(uuid) }
                volumeTable.varint(volume.device)
                body.count(volumeIndex.count - 1)
            }
            body.signed(Int64(bitPattern: identity.fileNumber &- previousFile))
            previousFile = identity.fileNumber
            var flags: UInt8 = 0
            if identity.logicalSize != nil { flags |= 1 }
            if identity.modificationTime != nil { flags |= 2 }
            if identity.statusChangeTime != nil { flags |= 4 }
            if identity.birthTime != nil { flags |= 8 }
            body.bytes.append(flags)
            if let size = identity.logicalSize { body.signed(size) }
            let base = identity.modificationTime?.seconds ?? 0
            if let time = identity.modificationTime { body.signed(time.seconds); body.signed(time.nanoseconds) }
            for time in [identity.statusChangeTime, identity.birthTime].compactMap({ $0 }) {
                body.signed(time.seconds &- base)
                body.signed(time.nanoseconds)
            }
            let metadata = entry.metadata
            let present: [Bool] = [metadata.capture != nil, metadata.camera != nil, metadata.lens != nil,
                metadata.film != nil, metadata.aperture != nil, metadata.shutter != nil, metadata.iso != nil,
                metadata.duration != nil, metadata.width != nil, metadata.height != nil,
                metadata.videoCodec != nil, metadata.frameRate != nil, metadata.videoPlayable,
                metadata.audioCodec != nil, metadata.audioPlayable,
                metadata.latitude != nil && metadata.longitude != nil]
            var mask: UInt64 = 0
            for (bit, isPresent) in present.enumerated() where isPresent { mask |= 1 << UInt64(bit) }
            body.varint(mask)
            stringReference(metadata.camera)
            stringReference(metadata.lens)
            stringReference(metadata.film)
            for value in [metadata.aperture, metadata.shutter, metadata.iso, metadata.duration,
                          metadata.width, metadata.height] { doubleReference(value) }
            stringReference(metadata.videoCodec)
            doubleReference(metadata.frameRate)
            stringReference(metadata.audioCodec)
            // Positions rarely repeat exactly, so they skip the Double table.
            if let latitude = metadata.latitude, let longitude = metadata.longitude {
                body.littleEndian(latitude.bitPattern)
                body.littleEndian(longitude.bitPattern)
            }
            if let capture = metadata.capture {
                let interval = capture.date.timeIntervalSinceReferenceDate
                let integral = interval.rounded(.towardZero) == interval && abs(interval) < 9.0e15
                var captureFlags = UInt8(Capture.sources.firstIndex(of: capture.source) ?? 0)
                if integral { captureFlags |= 1 << 3 }
                if capture.rawDateTime != nil { captureFlags |= 1 << 4 }
                if capture.subsecondDigits != nil { captureFlags |= 1 << 5 }
                if capture.utcOffset != nil { captureFlags |= 1 << 6 }
                body.bytes.append(captureFlags)
                if integral { body.signed(Int64(interval)) } else { body.littleEndian(interval.bitPattern) }
                if let raw = capture.rawDateTime { body.frontCoded(Array(raw.utf8), after: &previousRaw) }
                stringReference(capture.subsecondDigits)
                stringReference(capture.utcOffset)
            }
        }
        var output = header
        output.bytes.reserveCapacity(fixed + volumeTable.bytes.count + stringTable.bytes.count
                                     + doubleTable.bytes.count + body.bytes.count)
        output.count(volumeIndex.count)
        output.bytes.append(contentsOf: volumeTable.bytes)
        output.count(stringIndex.count)
        output.bytes.append(contentsOf: stringTable.bytes)
        output.count(doubleIndex.count)
        output.bytes.append(contentsOf: doubleTable.bytes)
        output.count(written)
        output.bytes.append(contentsOf: body.bytes)
        output.bytes.append(contentsOf: SHA256.hash(data: output.bytes))
        guard output.bytes.count <= maximumSnapshotBytes, !isCancelled() else { return nil }
        return Data(output.bytes)
    }

    /// Nil for corrupt, oversized, unsupported or foreign-context data. A
    /// snapshot whose binding matches but whose writer path differs (a UUID
    /// volume remounted elsewhere) returns paths rebased onto `folderPath`.
    static func decode(_ data: Data, context: String, folderPath: String, folderBinding: String? = nil,
                       isCancelled: @Sendable () -> Bool = { false }) -> [String: Entry]? {
        loadSnapshot(data, context: context, folderPath: folderPath, folderBinding: folderBinding ?? folderPath,
                     allowsOSBuildReuse: false, isCancelled: isCancelled).entries
    }

    struct SnapshotLoad {
        let entries: [String: Entry]?
        let reason: MissReason
    }

    static func loadSnapshot(_ data: Data, context: String, folderPath: String, folderBinding: String,
                                     allowsOSBuildReuse: Bool,
                                     isCancelled: @Sendable () -> Bool) -> SnapshotLoad {
        let absent = SnapshotLoad(entries: nil, reason: .none)
        guard data.count >= magic.count + 1 + BinarySnapshot.digestBytes, data.count <= maximumSnapshotBytes else { return absent }
        return data.withUnsafeBytes { raw -> SnapshotLoad in
            let payloadEnd = raw.count - BinarySnapshot.digestBytes
            guard raw.prefix(magic.count).elementsEqual(magic), raw[magic.count] == formatVersion,
                  SHA256.hash(data: UnsafeRawBufferPointer(rebasing: raw[0..<payloadEnd]))
                    .elementsEqual(raw[payloadEnd...]) else { return absent }
            var reader = BinarySnapshot.Reader(base: raw, offset: magic.count + 1, end: payloadEnd)
            guard let savedContext = try? reader.string(limit: maximumEntryBytes),
                  let binding = try? reader.string(limit: maximumEntryBytes) else { return absent }
            guard binding == folderBinding else { return SnapshotLoad(entries: nil, reason: .identity) }
            let reason = contextDifference(savedContext, context)
            guard reason == .hit || (allowsOSBuildReuse && reason.needsRecheck) else {
                return SnapshotLoad(entries: nil, reason: reason)
            }
            guard let entries = try? decodePayload(&reader, folderPath: folderPath, isCancelled: isCancelled)
            else { return absent }
            return SnapshotLoad(entries: entries, reason: reason)
        }
    }

    /// Directory URLs may end in "/"; compare paths below the folder without it.
    private static func pathPrefix(_ folderPath: String) -> String {
        folderPath.hasSuffix("/") ? folderPath : folderPath + "/"
    }

    private static func decodePayload(_ reader: inout BinarySnapshot.Reader, folderPath: String,
                                      isCancelled: @Sendable () -> Bool) throws -> [String: Entry]? {
        let writerPath = try reader.string(limit: maximumEntryBytes)
        // Only entries below the writer's folder can be rebased; others keep
        // their stored path and simply miss.
        let rebase: (old: [UInt8], new: [UInt8])? = writerPath == folderPath
            ? nil : (Array(pathPrefix(writerPath).utf8), Array(pathPrefix(folderPath).utf8))
        // Tables precede the entry count, so bound each by what the entry cap
        // can reference (at most one volume, ten strings and seven numbers per
        // entry), not just by remaining bytes, and poll cancellation.
        var volumes: [VolumeKey] = []
        let volumeCount = try reader.count(limit: min(reader.remaining / 3, maximumEntries))
        for index in 0..<volumeCount {
            if index % 4_096 == 0 && isCancelled() { return nil }
            let root = try reader.string(limit: maximumEntryBytes)
            let hasUUID = try reader.byte()
            guard hasUUID <= 1 else { throw BinarySnapshot.DecodeFailure() }
            let uuid = hasUUID == 1 ? try reader.string(limit: maximumEntryBytes) : nil
            volumes.append(VolumeKey(root: root, uuid: uuid, device: try reader.varint()))
        }
        var strings: [String] = []
        let stringCount = try reader.count(limit: min(reader.remaining, maximumEntries * 10))
        for index in 0..<stringCount {
            if index % 4_096 == 0 && isCancelled() { return nil }
            strings.append(try reader.string(limit: maximumEntryBytes))
        }
        var doubles: [Double] = []
        let doubleCount = try reader.count(limit: min(reader.remaining / 8, maximumEntries * 7))
        for index in 0..<doubleCount {
            if index % 4_096 == 0 && isCancelled() { return nil }
            doubles.append(Double(bitPattern: try reader.littleEndian()))
        }
        let entryLimit = min(maximumEntries, reader.remaining / 8)
        let count = try reader.count(limit: entryLimit)
        var result: [String: Entry] = [:]
        result.reserveCapacity(count)
        var previousPath: [UInt8] = []
        var previousRaw: [UInt8] = []
        var previousFile: UInt64 = 0
        func frontCoded(_ previous: inout [UInt8], requireIncreasing: Bool, ascii: Bool) throws {
            let shared = try reader.count(limit: previous.count)
            let length = try reader.count(limit: maximumEntryBytes)
            let suffix = try reader.slice(length)
            if ascii { guard suffix.allSatisfy({ $0 < 128 }) else { throw BinarySnapshot.DecodeFailure() } }
            if requireIncreasing {
                // Canonical strictly increasing order also proves uniqueness.
                guard let first = suffix.first, shared == previous.count || first > previous[shared] else {
                    throw BinarySnapshot.DecodeFailure()
                }
            }
            previous.removeSubrange(shared...)
            previous.append(contentsOf: suffix)
            guard previous.count <= maximumEntryBytes else { throw BinarySnapshot.DecodeFailure() }
        }
        func string(_ present: Bool) throws -> String? {
            present ? strings[try reader.count(limit: strings.count - 1)] : nil
        }
        func double(_ present: Bool) throws -> Double? {
            present ? doubles[try reader.count(limit: doubles.count - 1)] : nil
        }
        for offset in 0..<count {
            if offset % 1_024 == 0 && isCancelled() { return nil }
            try frontCoded(&previousPath, requireIncreasing: offset > 0, ascii: true)
            guard offset > 0 || !previousPath.isEmpty else { throw BinarySnapshot.DecodeFailure() }
            let path: String
            if let rebase, previousPath.starts(with: rebase.old) {
                path = String(decoding: rebase.new + previousPath[rebase.old.count...], as: UTF8.self)
            } else {
                path = String(decoding: previousPath, as: UTF8.self)
            }
            let volume = volumes[try reader.count(limit: volumes.count - 1)]
            let fileNumber = previousFile &+ UInt64(bitPattern: try reader.signed())
            previousFile = fileNumber
            let flags = try reader.byte()
            guard flags <= 15 else { throw BinarySnapshot.DecodeFailure() }
            let size: Int64? = flags & 1 != 0 ? try reader.signed() : nil
            let modification: FileOperationJournal.FileIdentity.Timestamp? = flags & 2 != 0
                ? .init(seconds: try reader.signed(), nanoseconds: try reader.signed()) : nil
            let base = modification?.seconds ?? 0
            let change: FileOperationJournal.FileIdentity.Timestamp? = flags & 4 != 0
                ? .init(seconds: base &+ (try reader.signed()), nanoseconds: try reader.signed()) : nil
            let birth: FileOperationJournal.FileIdentity.Timestamp? = flags & 8 != 0
                ? .init(seconds: base &+ (try reader.signed()), nanoseconds: try reader.signed()) : nil
            let identity = FileOperationJournal.FileIdentity(volumeRootPath: volume.root,
                volumeUUIDString: volume.uuid, systemNumber: volume.device, fileNumber: fileNumber,
                logicalSize: size, modificationTime: modification, statusChangeTime: change, birthTime: birth)
            let mask = try reader.varint()
            guard mask < 1 << 16 else { throw BinarySnapshot.DecodeFailure() }
            func has(_ bit: UInt64) -> Bool { mask & (1 << bit) != 0 }
            let camera = try string(has(1)), lens = try string(has(2)), film = try string(has(3))
            let aperture = try double(has(4)), shutter = try double(has(5)), iso = try double(has(6))
            let duration = try double(has(7)), width = try double(has(8)), height = try double(has(9))
            let videoCodec = try string(has(10)), frameRate = try double(has(11))
            let audioCodec = try string(has(13))
            var latitude: Double?, longitude: Double?
            if has(15) {
                latitude = MediaNumeric.latitude(Double(bitPattern: try reader.littleEndian()))
                longitude = MediaNumeric.longitude(Double(bitPattern: try reader.littleEndian()))
                guard latitude != nil, longitude != nil else { throw BinarySnapshot.DecodeFailure() }
            }
            var capture: Capture?
            if has(0) {
                let captureFlags = try reader.byte()
                let sourceCode = Int(captureFlags & 7)
                guard sourceCode < Capture.sources.count else { throw BinarySnapshot.DecodeFailure() }
                let interval = captureFlags & (1 << 3) != 0
                    ? Double(try reader.signed()) : Double(bitPattern: try reader.littleEndian())
                guard interval.isFinite else { throw BinarySnapshot.DecodeFailure() }
                var raw: String?
                if captureFlags & (1 << 4) != 0 {
                    try frontCoded(&previousRaw, requireIncreasing: false, ascii: false)
                    raw = String(decoding: previousRaw, as: UTF8.self)
                }
                capture = Capture(date: Date(timeIntervalSinceReferenceDate: interval),
                    source: Capture.sources[sourceCode], rawDateTime: raw,
                    subsecondDigits: try string(captureFlags & (1 << 5) != 0),
                    utcOffset: try string(captureFlags & (1 << 6) != 0))
                // Schemas 2 and 3 named the Mac's zone here when a file gave no offset.
                _ = try string(captureFlags & (1 << 7) != 0)
            }
            let metadata = Metadata(capture: capture, camera: camera, lens: lens, film: film,
                aperture: aperture, shutter: shutter, iso: iso, duration: duration, width: width,
                height: height, videoCodec: videoCodec, frameRate: frameRate, videoPlayable: has(12),
                audioCodec: audioCodec, audioPlayable: has(14), latitude: latitude, longitude: longitude)
            // Rebasing could only collide for paths outside the folder.
            guard result.updateValue(Entry(path: path, identity: identity, metadata: metadata),
                                     forKey: path) == nil else { throw BinarySnapshot.DecodeFailure() }
        }
        guard reader.remaining == 0 else { return nil }
        return result
    }
}
