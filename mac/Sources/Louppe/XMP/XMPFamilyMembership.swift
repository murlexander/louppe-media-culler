import Darwin
import Foundation

/// A fresh observation; it can't keep other programs from writing. Exact bytes
/// decide membership, normalized names only find possible owners.
struct XMPFamilyMembership: Equatable, Sendable {
    let parent: DurableFileIO.DirectoryBinding
    let paths: Set<XMPExactFileSystemPath>
    let identities: [XMPExactFileSystemPath: FileOperationJournal.FileIdentity]
    let applicationOwnerPaths: Set<XMPExactFileSystemPath>

    init(members: [XMPStemFamilyMember], applicationOwnerPaths: [XMPExactFileSystemPath] = []) throws {
        guard let first = members.first else { throw Changed() }
        parent = try DurableFileIO.DirectoryBinding(url: first.mediaPath.parent.url)
        paths = Set(members.map(\.mediaPath))
        self.applicationOwnerPaths = Set(applicationOwnerPaths)
        guard paths.count == members.count,
              self.applicationOwnerPaths.isSubset(of: paths) else { throw Changed() }
        identities = try Dictionary(uniqueKeysWithValues: members.map {
            ($0.mediaPath, try $0.scannedIdentity ?? FileOperationJournal.captureIdentity(at: $0.mediaPath.url))
        })
    }

    struct Changed: LocalizedError {
        var errorDescription: String? {
            L10n.text("The sidecar's media family changed or could not be verified. Rescan the folder before changing XMP.")
        }
    }

    func validate(removing moved: Set<XMPExactFileSystemPath> = [],
                  isCancelled: () -> Bool = { false }) throws {
        try parent.requireCurrentPath()
        let directory = try XMPExactFileSystemPath(url: parent.url)
        let sensitive = try Self.caseSensitivity(in: directory)
        let stems = try Set(paths.map { Filename.key(Filename.stem(try Self.name($0)), caseSensitive: sensitive) })
        let applicationStems = try Set(applicationOwnerPaths.map { Filename.key(try Self.name($0), caseSensitive: sensitive) })
        // Media with a nested stem matter only for a shared application packet.
        let actual = try Self.census(directory: directory, binding: parent,
                                      keys: stems.union(applicationStems),
                                      isCancelled: isCancelled) { name in
            stems.contains(Filename.key(Filename.stem(name), caseSensitive: sensitive))
                || applicationStems.contains(Filename.key(Filename.stem(name), caseSensitive: sensitive))
                || stems.contains(Filename.key(name, caseSensitive: sensitive))
        }
        guard actual == paths.subtracting(moved) else { throw Changed() }
        for (index, path) in actual.enumerated() {
            if index.isMultiple(of: 32) { try XMPSidecarResolver.checkCancellation(isCancelled) }
            guard let expected = identities[path],
                  try FileOperationJournal.captureIdentity(at: path.url) == expected else { throw Changed() }
        }
        try parent.requireCurrentPath()
    }

    /// Recovery knows no reviewed family, so any possible owner keeps the packet.
    static func hasPossibleOwners(packet: XMPExactFileSystemPath) throws -> Bool {
        let binding: DurableFileIO.DirectoryBinding
        do {
            binding = try DurableFileIO.DirectoryBinding(url: packet.parent.url)
        } catch DurableFileIO.IOError.system(_, _, let code) where code == ENOENT {
            // The emptied source folder may be gone, which proves there are no
            // owners. Any other error proves nothing and is thrown.
            return false
        }
        try binding.requireCurrentPath()
        let sensitive = try caseSensitivity(in: packet.parent)
        let packetStem = Filename.key(Filename.stem(try name(packet)), caseSensitive: sensitive)
        let found = try census(directory: packet.parent, binding: binding, keys: [packetStem]) { name in
            Filename.key(Filename.stem(name), caseSensitive: sensitive) == packetStem || Filename.key(name, caseSensitive: sensitive) == packetStem
        }
        try binding.requireCurrentPath()
        return !found.isEmpty
    }

    /// True when a current owner needs the canonical packet. Never adopts someone
    /// else's file, or discards the only packet of an old plan.
    static func retainPacketIfOwned(packet: XMPExactFileSystemPath,
                                    artifact: URL?,
                                    identity: FileOperationJournal.FileIdentity,
                                    digest: Data?) throws -> Bool {
        guard try hasPossibleOwners(packet: packet) else { return false }
        let binding = try DurableFileIO.DirectoryBinding(url: packet.parent.url)
        let canonicalExists = packet.entryExists
        guard !(canonicalExists && artifact != nil) else { throw Changed() }
        let location = canonicalExists ? packet.url : artifact
        guard let location, let digest else { throw Changed() }
        try FileOperationJournal.requireIdentity(identity, at: location, includeStatusChange: false)
        guard try FileOperationJournal.contentDigest(at: location) == digest else { throw Changed() }
        let directory = try DurableFileIO.BoundDirectory(binding)
        if !canonicalExists {
            try directory.move(location, to: packet.url, in: directory, strategy: .exclusivePOSIX)
        }
        try directory.syncRename(to: directory, policy: .required)
        try binding.requireCurrentPath()
        try FileOperationJournal.requireIdentity(identity, at: packet.url, includeStatusChange: false)
        guard try FileOperationJournal.contentDigest(at: packet.url) == digest else { throw Changed() }
        return true
    }

    static func caseSensitivity(in directory: XMPExactFileSystemPath) throws -> Bool {
        try requireKnownCaseSensitivity(directory.url.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
            .volumeSupportsCaseSensitiveNames)
    }

    static func requireKnownCaseSensitivity(_ value: Bool?) throws -> Bool {
        guard let value else { throw Changed() }
        return value
    }

    /// `keys` holds every `key` that `matches` can accept for a name or its stem.
    static func census(directory: XMPExactFileSystemPath, binding: DurableFileIO.DirectoryBinding,
                       keys: Set<String>, isCancelled: () -> Bool = { false },
                       matches: (String) -> Bool) throws -> Set<XMPExactFileSystemPath> {
        // An ASCII name normalizes to itself, so only an ASCII key can equal it.
        let plainKeys = keys.filter { $0.utf8.allSatisfy { $0 < 0x80 } }.map { $0.utf8.map(lowercased) }
        return try autoreleasepool {
            try XMPSidecarResolver.checkCancellation(isCancelled)
            let descriptor = directory.withFileSystemRepresentation {
                Darwin.open($0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            }
            guard descriptor >= 0 else { throw Changed() }
            var status = Darwin.stat()
            guard Darwin.fstat(descriptor, &status) == 0, binding.matches(status) else {
                Darwin.close(descriptor)
                throw Changed()
            }
            guard let stream = Darwin.fdopendir(descriptor) else {
                Darwin.close(descriptor)
                throw Changed()
            }
            defer { Darwin.closedir(stream) }
            var result = Set<XMPExactFileSystemPath>()
            var visited = 0
            while true {
                if visited.isMultiple(of: 32) { try XMPSidecarResolver.checkCancellation(isCancelled) }
                errno = 0
                guard let entry = Darwin.readdir(stream) else {
                    guard errno == 0 else { throw Changed() }
                    break
                }
                let length = Int(entry.pointee.d_namlen)
                let (isDots, isOther) = withUnsafeBytes(of: &entry.pointee.d_name) { bytes in
                    let name = bytes.prefix(length)
                    return (name.elementsEqual(".".utf8) || name.elementsEqual("..".utf8), cannotEqual(plainKeys, name))
                }
                if isDots { continue }
                visited += 1
                if isOther { continue }
                let component = withUnsafeBytes(of: &entry.pointee.d_name) { Data($0.prefix(length)) }
                // Never a media file or packet: see `XMPSidecarResolver.hasUnicodeName`.
                guard let name = String(data: component, encoding: .utf8) else { continue }
                guard matches(name),
                      FolderScanner.isRecognizedExtension((name as NSString).pathExtension) else { continue }
                let path = try directory.appending(componentBytes: component)
                try requireRegular(path)
                result.insert(path)
            }
            try XMPSidecarResolver.checkCancellation(isCancelled)
            #if LOUPPE_TEST_SEAMS
            XMPBoundaryMetrics.shared.record(visited: visited)
            #endif
            return result
        }
    }

    /// True for an ASCII name that, in any letter case, equals none of `keys`
    /// with or without its extension. Names with other characters stay in.
    private static func cannotEqual(_ keys: [[UInt8]], _ name: Slice<UnsafeRawBufferPointer>) -> Bool {
        var stem = 0
        for (index, byte) in name.enumerated() {
            if byte >= 0x80 { return false }
            if byte == UInt8(ascii: ".") { stem = index }
        }
        return !keys.contains { key in
            (key.count == name.count || key.count == stem)
                && zip(key, name).allSatisfy { $0 == lowercased($1) }
        }
    }

    private static func lowercased(_ byte: UInt8) -> UInt8 {
        (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(byte) ? byte | 0x20 : byte
    }

    static func requireRegular(_ path: XMPExactFileSystemPath) throws {
        var info = Darwin.stat()
        guard path.withFileSystemRepresentation({ Darwin.lstat($0, &info) }) == 0,
              info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
              // Nothing can read a camera's stand-in, and only its name counts here.
              path.withFileSystemRepresentation({ Darwin.access($0, R_OK) }) == 0 || CameraFolder.containing(path.url) != nil else { throw Changed() }
    }
    static func name(_ path: XMPExactFileSystemPath) throws -> String {
        guard let result = String(data: path.lastComponentBytes, encoding: .utf8) else { throw Changed() }
        return result
    }
}

#if LOUPPE_TEST_SEAMS
/// Counts the entries every census of a job visits.
final class XMPBoundaryMetrics: @unchecked Sendable {
    static let shared = XMPBoundaryMetrics()
    private let lock = NSLock()
    private var entries: Int? = nil
    func start() { lock.lock(); entries = 0; lock.unlock() }
    func record(visited: Int) {
        lock.lock()
        if entries != nil { entries! += visited }
        lock.unlock()
    }
    func stop() -> Int {
        lock.lock(); defer { lock.unlock() }
        let result = entries ?? 0
        entries = nil
        return result
    }
}
#endif
