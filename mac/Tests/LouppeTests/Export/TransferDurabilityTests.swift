import CryptoKit
import Darwin
import Foundation
import XCTest
@testable import Louppe

/// Copy flush order (AUD-13), within-file progress and Stop (AUD-15), and the
/// path-based ExFAT Move window (AUD-05), all on disposable files.
final class TransferDurabilityTests: XCTestCase {

    // MARK: AUD-15 descriptor copy progress and Stop

    /// One source, copied byte by byte (the "no dump" flag rules out a clone)
    /// and then cloned: everything the system stores about the two must match.
    func testDescriptorCopyReportsWritesAndCloneMatchesItsMetadataAndForks() throws {
        let fixture = try Fixture(named: "DescriptorProgress")
        defer { fixture.remove() }
        let source = fixture.source.appendingPathComponent("CLIP.MOV")
        let contents = Self.patternedData(count: 9 * 1_048_576 + 123)
        try contents.write(to: source)
        try setXattr("com.louppe.test", Data("label".utf8), on: source)
        try setXattr("com.apple.quarantine", Data("0081;65000000;Safari;".utf8), on: source)
        try setXattr("com.apple.metadata:_kMDItemUserTags", Data("tag".utf8), on: source)
        try setXattr("com.apple.FinderInfo", Data([0x54, 0x45, 0x58, 0x54] + [UInt8](repeating: 0, count: 28)), on: source)
        let fork = Data(repeating: 0x5A, count: 70_000)
        try setXattr(XATTR_RESOURCEFORK_NAME, fork, on: source)
        try setACL("!#acl 1\ngroup:ABCDEFAB-CDEF-ABCD-EFAB-CDEF0000000C:everyone:12:deny:chown\n", on: source)
        // The source's folder and the destination differ, so inherited rules count too.
        try setACL("!#acl 1\ngroup:ABCDEFAB-CDEF-ABCD-EFAB-CDEF00000014:staff:20:allow,file_inherit:read\n", on: fixture.destination)
        let modified = Date(timeIntervalSince1970: 1_600_000_000)
        try FileManager.default.setAttributes([
            .creationDate: Date(timeIntervalSince1970: 1_500_000_000),
            .modificationDate: modified, .posixPermissions: 0o440,
        ], ofItemAtPath: source.path)
        let directory = try DurableFileIO.BoundDirectory(.init(url: fixture.destination))
        func copy(_ name: String, flags: Int32) throws -> (url: URL, reports: [Int64]) {
            XCTAssertEqual(chflags(source.path, UInt32(flags)), 0)
            let target = fixture.destination.appendingPathComponent(name)
            var reports: [Int64] = []
            let identity = try FileOperationJournal.captureIdentity(at: source)
            try directory.copy(from: source, to: target, expectedSourceIdentity: identity,
                               progress: { reports.append($0); return true })
            XCTAssertEqual(try FileOperationJournal.captureIdentity(at: source), identity, name)
            return (target, reports)
        }

        let copied = try copy(".copy.partial", flags: UF_NODUMP | UF_HIDDEN)
        XCTAssertGreaterThan(copied.reports.count, 2, "a large file must report progress before it completes")
        XCTAssertEqual(copied.reports, copied.reports.sorted(), "copied bytes never move backwards")
        XCTAssertLessThan(copied.reports.first ?? .max, Int64(contents.count))
        XCTAssertEqual(copied.reports.last, Int64(contents.count))
        XCTAssertEqual(try xattr(XATTR_RESOURCEFORK_NAME, of: copied.url), fork)
        let cloned = try copy(".clone.partial", flags: UF_HIDDEN)
        XCTAssertEqual(cloned.reports, [Int64(contents.count)], "a clone reports once")
        XCTAssertEqual(chflags(copied.url.path, UInt32(UF_HIDDEN)), 0)
        XCTAssertEqual(try everything(about: cloned.url), try everything(about: copied.url))
        XCTAssertEqual(try Data(contentsOf: cloned.url), contents)
        XCTAssertEqual(try Data(contentsOf: copied.url), contents)

        // An ACL that forbids date changes, on the source or passed on by the folder.
        let deny = "group:ABCDEFAB-CDEF-ABCD-EFAB-CDEF0000000C:everyone:12:deny"
        try setACL("!#acl 1\n\(deny):writeattr\n", on: source)
        XCTAssertEqual(try copy(".source-acl.partial", flags: UF_HIDDEN).reports.count, 1)
        try setACL("!#acl 1\n\(deny),file_inherit:writeattr\n", on: fixture.destination)
        XCTAssertEqual(try copy(".folder-acl.partial", flags: UF_HIDDEN).reports.count, 1)
    }

    func testDescriptorCopyStopThrowsAndLeavesPartialForCallerCleanup() throws {
        let fixture = try Fixture(named: "DescriptorStop")
        defer { fixture.remove() }
        let source = fixture.source.appendingPathComponent("CLIP.MOV")
        let contents = Self.patternedData(count: 8 * 1_048_576)
        try contents.write(to: source)
        XCTAssertEqual(chflags(source.path, UInt32(UF_NODUMP)), 0) // A byte copy, not a clone.
        let directory = try DurableFileIO.BoundDirectory(.init(url: fixture.destination))
        let temporary = fixture.destination.appendingPathComponent(".copy.partial")
        var calls = 0

        XCTAssertThrowsError(try directory.copy(from: source, to: temporary,
            expectedSourceIdentity: FileOperationJournal.captureIdentity(at: source), progress: { _ in
            calls += 1
            return false
        })) { error in
            XCTAssertEqual(error as? DurableFileIO.CopyStopped, DurableFileIO.CopyStopped())
        }
        XCTAssertEqual(calls, 1, "Stop takes effect at the next write")
        let partial = try FileManager.default.attributesOfItem(atPath: temporary.path)
        XCTAssertLessThan((partial[.size] as? NSNumber)?.intValue ?? .max, contents.count)
        XCTAssertEqual(try Data(contentsOf: source), contents)
    }

    /// The error callback must keep failing the copy with the real errno;
    /// CONTINUE would retry forever and ECANCELED would look like a Stop.
    func testDescriptorCopyWriteFailureKeepsRealErrorWithProgressCallback() throws {
        let images = try DisposableImages(named: "CopyENOSPC")
        defer { images.cleanUp() }
        let mount: URL
        do {
            mount = try images.attachNew(megabytes: 4, fileSystem: "ExFAT", name: "LWS4FULL")
        } catch {
            throw XCTSkip("hdiutil unavailable: \(error)")
        }
        let fixture = try Fixture(named: "CopyENOSPC")
        defer { fixture.remove() }
        let source = fixture.source.appendingPathComponent("CLIP.MOV")
        try Self.patternedData(count: 8 * 1_048_576).write(to: source)
        let directory = try DurableFileIO.BoundDirectory(.init(url: mount))
        var calls = 0
        XCTAssertThrowsError(try directory.copy(
            from: source, to: mount.appendingPathComponent("FULL.partial"),
            expectedSourceIdentity: FileOperationJournal.captureIdentity(at: source),
            progress: { _ in calls += 1; return true }
        )) { error in
            XCTAssertNil(error as? DurableFileIO.CopyStopped)
            XCTAssertEqual((error as NSError).domain, NSPOSIXErrorDomain)
            XCTAssertNotEqual((error as NSError).code, Int(ECANCELED))
        }
        XCTAssertGreaterThan(calls, 0)
    }

    // MARK: AUD-15 worker progress and Stop inside one file

    func testCopyReportsBytesWithinOneLargeFile() throws {
        let fixture = try Fixture(named: "InFileProgress")
        defer { fixture.remove() }
        let source = fixture.source.appendingPathComponent("CLIP.MOV")
        let size = 48 * 1_048_576
        try Self.patternedData(count: size).write(to: source)
        XCTAssertEqual(chflags(source.path, UInt32(UF_NODUMP)), 0) // A byte copy, not a clone.
        let recorder = ProgressRecorder()
        let result = ExportWorker.copy(
            [Self.item(source, size: Int64(size))], to: fixture.destination,
            journalDirectory: fixture.journals,
            progress: { _, _ in }, byteProgress: recorder.record
        )
        XCTAssertEqual(result.copiedFiles, 1, result.failureMessage ?? "")
        let values = recorder.values
        XCTAssertTrue(values.contains { $0.completed > 0 && $0.completed < Int64(size) },
                      "progress must move before the file finishes: \(values)")
        XCTAssertEqual(values.map(\.completed), values.map(\.completed).sorted())
        XCTAssertEqual(values.last?.completed, Int64(size))
        XCTAssertEqual(try Self.digest(fixture.destination.appendingPathComponent("CLIP.MOV")),
                       try Self.digest(source))
    }

    func testStopDuringLargeFileRemovesOnlyRecordedPartialAndKeepsOriginal() throws {
        let fixture = try Fixture(named: "InFileStop")
        defer { fixture.remove() }
        let source = fixture.source.appendingPathComponent("CLIP.MOV")
        let size = 32 * 1_048_576
        try Self.patternedData(count: size).write(to: source)
        XCTAssertEqual(chflags(source.path, UInt32(UF_NODUMP)), 0) // A byte copy, not a clone.
        let before = try Self.digest(source)
        let cancellation = ExportWorker.CancelFlag()
        let recorder = ProgressRecorder()
        let result = ExportWorker.copy(
            [Self.item(source, size: Int64(size))], to: fixture.destination,
            journalDirectory: fixture.journals,
            isCancelled: { cancellation.isSet },
            cancellationReason: { cancellation.reason },
            progress: { _, _ in },
            byteProgress: { completed, total in
                recorder.record(completed: completed, total: total)
                if completed > 0, completed < total { cancellation.request(.userConfirmed) }
            }
        )
        XCTAssertTrue(result.cancelled)
        XCTAssertEqual(result.cancellationReason, .userConfirmed)
        XCTAssertEqual(result.copiedFiles, 0)
        XCTAssertEqual(result.failedPhotos, 0)
        XCTAssertEqual(result.inconsistentPhotos, 0)
        XCTAssertFalse(result.requiresRecovery)
        XCTAssertNil(result.failureMessage)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: fixture.destination.path), [])
        XCTAssertFalse(FileOperationJournal.hasPendingOperations(directory: fixture.journals))
        XCTAssertEqual(try Self.digest(source), before)
        XCTAssertEqual(recorder.values.last?.completed, 0, "rolled-back bytes are retracted at once")
    }

    func testStopDuringSecondPairMemberRollsBackCopiedFirstMember() throws {
        let fixture = try Fixture(named: "PairStop")
        defer { fixture.remove() }
        let raw = fixture.source.appendingPathComponent("A.RAF")
        let jpeg = fixture.source.appendingPathComponent("A.JPG")
        try Self.patternedData(count: 4_096).write(to: raw)
        try Self.patternedData(count: 24 * 1_048_576).write(to: jpeg)
        XCTAssertEqual(chflags(jpeg.path, UInt32(UF_NODUMP)), 0) // A byte copy, not a clone.
        let hashes = try [Self.digest(raw), Self.digest(jpeg)]
        let foreign = fixture.destination.appendingPathComponent("UNRELATED.JPG")
        try Data("keep me".utf8).write(to: foreign)
        let cancellation = ExportWorker.CancelFlag()
        let item = PhotoItem(id: "A.RAF", primaryURL: raw, pairedURL: jpeg,
            captureDate: nil, cameraModel: nil, lensModel: nil,
            fileSize: 4_096, pairedFileSize: 24 * 1_048_576, rating: .yes)
        let destination = fixture.destination
        // Stop only once the RAW is copied and the JPEG's data copy has
        // started writing, so the Stop lands inside the second file.
        let isCancelled: @Sendable () -> Bool = {
            if cancellation.isSet { return true }
            let names = (try? FileManager.default.contentsOfDirectory(atPath: destination.path)) ?? []
            let writing = names.contains { name in
                name.hasSuffix("-1.partial")
                    && ((try? FileManager.default.attributesOfItem(
                        atPath: destination.appendingPathComponent(name).path
                    )[.size] as? NSNumber)?.intValue ?? 0) > 0
            }
            if names.contains(where: { $0.hasSuffix("-0.partial") }), writing { cancellation.request(.userConfirmed) }
            return cancellation.isSet
        }
        let result = ExportWorker.copy(
            [item], to: fixture.destination, journalDirectory: fixture.journals,
            isCancelled: isCancelled,
            cancellationReason: { cancellation.reason },
            progress: { _, _ in }
        )
        XCTAssertTrue(result.cancelled)
        XCTAssertEqual(result.copiedFiles, 0)
        XCTAssertEqual(result.inconsistentPhotos, 0)
        XCTAssertFalse(result.requiresRecovery)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: fixture.destination.path),
                       ["UNRELATED.JPG"])
        XCTAssertEqual(try Data(contentsOf: foreign), Data("keep me".utf8))
        XCTAssertEqual(try [Self.digest(raw), Self.digest(jpeg)], hashes)
        XCTAssertFalse(FileOperationJournal.hasPendingOperations(directory: fixture.journals))
    }

    /// A Finder-locked photo: its copy ends up locked, like Finder's own. A Stop
    /// removes copies whose lock is still on, and recovery finishes a journal
    /// that 1.15 and earlier left with a locked temporary, without touching a
    /// locked file that isn't the recorded copy.
    func testLockedPhotoCopiesLockedAndNeverBlocksCleanupOrRecovery() throws {
        let fixture = try Fixture(named: "Locked")
        let source = fixture.source.appendingPathComponent("A.JPG")
        let copy = fixture.destination.appendingPathComponent("A.JPG")
        defer {
            for url in (try? fixture.regularFiles()) ?? [] { chflags(url.path, 0) }
            fixture.remove()
        }
        func flags(_ url: URL) -> UInt32? {
            var status = stat()
            return lstat(url.path, &status) == 0 ? status.st_flags : nil
        }
        let bytes = Self.patternedData(count: 100_000)
        try bytes.write(to: source)
        XCTAssertEqual(chflags(source.path, UInt32(UF_IMMUTABLE)), 0)
        let original = try FileOperationJournal.captureIdentity(at: source)
        let item = Self.item(source, size: 100_000)

        // Stop once the temporary holds everything, lock included.
        let stopped = ExportWorker.copy([item], to: fixture.destination, journalDirectory: fixture.journals,
            isCancelled: { ((try? fixture.regularFiles()) ?? []).contains { $0.pathExtension == "partial" } },
            testHooks: .init(fileCopier: { from, to in
                try FileManager().copyItem(at: from, to: to)
                throw DurableFileIO.CopyStopped()
            }), progress: { _, _ in })
        XCTAssertTrue(stopped.cancelled)
        XCTAssertFalse(stopped.requiresRecovery)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: fixture.destination.path), [])
        XCTAssertFalse(FileOperationJournal.hasPendingOperations(directory: fixture.journals))

        let result = ExportWorker.copy([item], to: fixture.destination,
                                       journalDirectory: fixture.journals, progress: { _, _ in })
        XCTAssertEqual(result.copiedFiles, 1, result.failureMessage ?? "")
        XCTAssertFalse(result.requiresRecovery)
        XCTAssertEqual(try Data(contentsOf: copy), bytes)
        XCTAssertEqual(flags(copy), UInt32(UF_IMMUTABLE))
        chflags(copy.path, 0)
        try FileManager.default.removeItem(at: copy)

        // Earlier versions stopped here: staged, still locked, never renamed.
        for foreign in [true, false] {
            var writer: FileOperationJournal.Writer? = try FileOperationJournal.start(kind: .exportCopy,
                seeds: [.init(itemID: "A.JPG", source: source, destination: copy, expectedIdentity: original)],
                directory: fixture.journals)
            let temporary = try XCTUnwrap(writer?.temporaryURL(at: 0))
            try writer?.mark(.started, fileAt: 0)
            try FileManager.default.copyItem(at: source, to: temporary)
            try writer?.mark(.staged, fileAt: 0, identityAt: temporary)
            if foreign {
                chflags(temporary.path, 0)
                try FileManager.default.removeItem(at: temporary)
                try FileManager.default.copyItem(at: source, to: temporary)
            }
            writer = nil
            let report = FileOperationJournal.recoverPendingOperations(directory: fixture.journals)
            XCTAssertEqual(report.unresolvedOperations, foreign ? 1 : 0)
            XCTAssertEqual(flags(foreign ? temporary : copy), UInt32(UF_IMMUTABLE))
            XCTAssertEqual(try Data(contentsOf: foreign ? temporary : copy), bytes)
            if foreign {
                XCTAssertEqual(FileOperationJournal.keepFilesAsTheyAreAndForgetPendingOperations(
                    directory: fixture.journals).unresolvedOperations, 0)
            }
        }
        XCTAssertFalse(FileOperationJournal.hasPendingOperations(directory: fixture.journals))
        XCTAssertEqual(try FileOperationJournal.captureIdentity(at: source), original, "the original is untouched")
        XCTAssertEqual(flags(source), UInt32(UF_IMMUTABLE))
    }

    // MARK: AUD-13 flush order and count

    /// Per file: started checkpoint, temporary, its directory entry, staged
    /// checkpoint, published directory, completed record. A barrier stands in
    /// for a full flush only right before one that covers it; when that one is
    /// refused, both items get their own. Three photos keep that order and share
    /// each full flush: every file is written out before the flush that covers it.
    func testCopyFlushesEachBoundaryOnceInDurableOrder() throws {
        let record = "J~f J+d", separateRecord = "J~f J!d J+f J+d"
        let records = "J-f J-f J-f J~d J+d", refusedRecords = "J-f J-f J-f J~d J!d J+d"
        let completed = "J-f J-d J-f J-d J-f J-d"
        // The plan and the end marker stay ahead of the rename that follows them,
        // whose flush covers both.
        let edge = "J-f J~d J~d J+d"
        for (count, injected, refusing, expected) in [
            (1, false, false, "\(record) T~f D+d \(record) D+d J-f J-d"),
            (1, true, false, "\(record) T+f D+d \(record) D+d J-f J-d"),
            (1, false, true, "\(separateRecord) T~f D!d T+f D+d \(separateRecord) D+d J-f J-d"),
            (3, false, false, "\(records) T-f T-f T-f D+d \(records) D+d \(completed)"),
            (3, false, true, "\(refusedRecords) T-f T-f T-f D!d D+d \(refusedRecords) D!d D+d \(completed)"),
        ] {
            let fixture = try Fixture(named: "Flush")
            defer { fixture.remove() }
            var items: [PhotoItem] = []
            for index in 0..<count {
                let url = fixture.source.appendingPathComponent("IMG_\(index).JPG")
                try Data("photo \(index)".utf8).write(to: url)
                items.append(Self.item(url, size: 7))
            }
            let log = SyncLog()
            let copier: ExportWorker.FileCopier? = injected
                ? { @Sendable source, target in try FileManager().copyItem(at: source, to: target) } : nil
            let result = DurableFileIO.observingSyncsForTesting(log.record, sharedSyncError: refusing ? ENOTSUP : 0) {
                ExportWorker.copy(items, to: fixture.destination,
                    journalDirectory: fixture.journals, testHooks: .init(fileCopier: copier),
                    progress: { _, _ in })
            }
            XCTAssertEqual(result.copiedFiles, count, result.failureMessage ?? "")
            let signature = log.events.compactMap { fixture.classify($0) }.joined(separator: " ")
            XCTAssertEqual(signature, "\(edge) \(expected) \(edge) J-d",
                           "\(count) files, injected \(injected), refusing \(refusing)")
        }
    }

    /// A real flush error stops the job; only an unsupported flush is retried per item.
    func testSharedFlushErrorStopsCopyBeforeAnyFile() throws {
        let fixture = try Fixture(named: "FlushError")
        defer { fixture.remove() }
        let source = fixture.source.appendingPathComponent("IMG.JPG")
        try Data("photo".utf8).write(to: source)
        let log = SyncLog()
        let result = DurableFileIO.observingSyncsForTesting(log.record, sharedSyncError: EIO) {
            ExportWorker.copy([Self.item(source, size: 5)], to: fixture.destination,
                journalDirectory: fixture.journals, progress: { _, _ in })
        }
        XCTAssertEqual(result.copiedFiles, 0)
        XCTAssertTrue(result.journalFailure)
        let signature = log.events.compactMap { fixture.classify($0) }.joined(separator: " ")
        XCTAssertTrue(signature.contains("J~f J!d J-f"), signature)
        XCTAssertFalse(signature.contains("T"), signature)
    }

    /// Both renames of a Move between folders: new name first, then the old one gone.
    func testMoveFlushesBothFoldersInDurableOrder() throws {
        let alone = "J~f J+d D~d S+d J~f J+d D+d J-f J-d"
        for (count, isInternal, refusing, expected) in [
            (1, true, false, alone),
            // A drive that can be pulled out never holds two photos on their way.
            (2, false, false, "\(alone) \(alone)"),
            (2, true, false, "J-f J-f J~d J+d D~d S+d J-f J-f J~d J+d D+d J-f J-d J-f J-d"),
            (1, true, true, "J~f J!d J+f J+d D~d S!d D+d S+d J~f J!d J+f J+d D+d J-f J-d"),
        ] {
            let fixture = try Fixture(named: "MoveFlush")
            defer { fixture.remove() }
            let items = try (0..<count).map { index in
                let source = fixture.source.appendingPathComponent("IMG_\(index).JPG")
                try Data("photo".utf8).write(to: source)
                return Self.item(source, size: 5)
            }
            let log = SyncLog()
            let result = DurableFileIO.observingSyncsForTesting(
                log.record, sharedSyncError: refusing ? ENOTSUP : 0, onInternalDrive: isInternal
            ) {
                ExportWorker.move(items, to: fixture.destination,
                    journalDirectory: fixture.journals, progress: { _, _ in })
            }
            XCTAssertEqual(result.movedFiles, count, result.failureMessage ?? "")
            let signature = log.events.compactMap { fixture.classify($0) }.joined(separator: " ")
            XCTAssertTrue(signature.contains(expected), "\(count) files, internal \(isInternal), refusing \(refusing): \(signature)")
        }
    }

    // MARK: One file of a batch fails

    /// Photos that share flushes still fail alone. A changed original or a taken
    /// name costs only its own photo; a lost journal record also ends the job, so
    /// the photos behind it stay where they were. Each failure hits the first, a
    /// middle and the last file, and nothing is lost, split or left half-named.
    func testOneFailingFileInABatchLeavesTheOthersAsIfTheyHadGoneAlone() throws {
        for moves in [false, true] {
            for failure in BatchFailure.allCases where moves || failure != .nameTaken {
                for failing in [0, 3, 6] { // A pair's RAW, a pair's JPEG, a lone photo.
                    let label = "\(moves ? "move" : "copy") \(failure) file \(failing)"
                    let fixture = try Fixture(named: "BatchFailure")
                    defer { fixture.remove() }
                    var names: [String] = [], items: [PhotoItem] = [], photoOfFile: [Int] = []
                    for photo in 0..<4 {
                        let members = photo < 3 ? ["P\(photo).NEF", "P\(photo).JPG"] : ["P\(photo).NEF"]
                        let urls = try members.map { name in
                            let url = fixture.source.appendingPathComponent(name)
                            try Data(name.utf8).write(to: url)
                            return url
                        }
                        names += members
                        photoOfFile += members.map { _ in photo }
                        items.append(PhotoItem(id: members[0], primaryURL: urls[0], pairedURL: urls.dropFirst().first,
                            captureDate: nil, cameraModel: nil, lensModel: nil, fileSize: 6,
                            pairedFileSize: urls.count > 1 ? 6 : 0, rating: .yes))
                    }
                    let injector = BatchFailureInjector(failure, file: failing, name: names[failing], fixture: fixture)
                    let (files, failed, inconsistent) = DurableFileIO.observingSyncsForTesting({ _ in injector.poll() }) {
                        if moves {
                            let result = ExportWorker.move(items, to: fixture.destination,
                                journalDirectory: fixture.journals, progress: { _, _ in })
                            return (result.movedFiles, result.failedPhotos, result.inconsistentPhotos)
                        }
                        let result = ExportWorker.copy(items, to: fixture.destination,
                            journalDirectory: fixture.journals, progress: { _, _ in })
                        return (result.copiedFiles, result.failedPhotos, result.inconsistentPhotos)
                    }
                    XCTAssertTrue(injector.fired, label)
                    let lost = photoOfFile[failing]
                    let survives = { (photo: Int) in failure.endsJob ? photo < lost : photo != lost }
                    let expected = names.indices.filter { survives(photoOfFile[$0]) }.map { names[$0] }
                    XCTAssertEqual(files, expected.count, label)
                    XCTAssertEqual(failed, (0..<4).filter { !survives($0) }.count, label)
                    XCTAssertEqual(inconsistent, 0, label)
                    XCTAssertFalse(FileOperationJournal.hasPendingOperations(directory: fixture.journals), label)
                    func contents(of folder: URL) throws -> [String: String] {
                        try Dictionary(uniqueKeysWithValues: FileManager.default.contentsOfDirectory(atPath: folder.path).map {
                            ($0, String(decoding: try Data(contentsOf: folder.appendingPathComponent($0)), as: UTF8.self))
                        })
                    }
                    var destination = Dictionary(uniqueKeysWithValues: expected.map { ($0, $0) })
                    if failure == .nameTaken { destination[names[failing]] = "foreign" }
                    XCTAssertEqual(try contents(of: fixture.destination), destination, label)
                    let home = moves ? names.filter { !expected.contains($0) } : names
                    XCTAssertEqual(try contents(of: fixture.source),
                                   Dictionary(uniqueKeysWithValues: home.map { ($0, $0) }), label)
                }
            }
        }
    }

    /// The folder is moved in Finder while a batch has temporary or final names.
    /// No path leads to the originals any more; all of them still go home.
    func testFolderMovedDuringABatchMoveSendsEveryOriginalHome() throws {
        for (movesSource, onceNamed) in [(false, false), (false, true), (true, false)] {
            let label = "\(movesSource ? "source" : "destination") moved, final names \(onceNamed)"
            let fixture = try Fixture(named: "FolderMoved")
            defer { fixture.remove() }
            let names = (0..<4).map { "P\($0).NEF" }
            let items = try names.map { name in
                let url = fixture.source.appendingPathComponent(name)
                try Data(name.utf8).write(to: url)
                return Self.item(url, size: 6)
            }
            let away = fixture.root.appendingPathComponent("Away")
            let result = DurableFileIO.observingSyncsForTesting({ _ in
                let arrived = (try? FileManager.default.contentsOfDirectory(atPath: fixture.destination.path)) ?? []
                guard arrived.contains(where: { onceNamed ? $0 == names[0] : $0.hasSuffix(".partial") }) else { return }
                try? FileManager.default.moveItem(at: movesSource ? fixture.source : fixture.destination, to: away)
            }) {
                ExportWorker.move(items, to: fixture.destination,
                    journalDirectory: fixture.journals, progress: { _, _ in })
            }
            XCTAssertEqual(result.movedFiles, 0, label)
            XCTAssertEqual(result.inconsistentPhotos, 0, label)
            XCTAssertFalse(FileOperationJournal.hasPendingOperations(directory: fixture.journals), label)
            let home = movesSource ? away : fixture.source, left = movesSource ? fixture.destination : away
            for name in names {
                XCTAssertEqual(try Data(contentsOf: home.appendingPathComponent(name)), Data(name.utf8), label)
            }
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: left.path), [], label)
        }
    }

    // MARK: AUD-05 path-based ExFAT Move window

    /// Replaces a parent in the narrow window after Louppe rechecked its bound
    /// folders and before Foundation's path-based ExFAT move. Runs locally
    /// with the forced fallback and, when provided, on a disposable ExFAT
    /// mount (LOUPPE_FILE_VOLUME_ROOT + LOUPPE_FILE_VOLUME_FS=exfat).
    func testFoundationMoveWindowReplacementNeverLosesOrOverwritesFiles() throws {
        var bases: [(URL, String)] = [(FileManager.default.temporaryDirectory, "local")]
        let environment = ProcessInfo.processInfo.environment
        if let root = environment["LOUPPE_FILE_VOLUME_ROOT"], environment["LOUPPE_FILE_VOLUME_FS"] == "exfat",
           root.hasPrefix("/Volumes/Louppe") {
            let volume = URL(fileURLWithPath: root, isDirectory: true)
            XCTAssertEqual(SourceOrganizationStorageSafety.detect(at: volume).fileSystemName, "exfat")
            bases.append((volume, "exfat"))
        }
        for (base, label) in bases {
            for replaceSource in [false, true] {
                try assertFoundationWindowReplacement(base: base, label: "\(label) replaceSource=\(replaceSource)",
                                                      replaceSource: replaceSource)
            }
        }
    }

    private func assertFoundationWindowReplacement(base: URL, label: String, replaceSource: Bool) throws {
        let fixture = try Fixture(named: "FoundationWindow", base: base)
        defer { fixture.remove() }
        let source = fixture.source.appendingPathComponent("PHOTO.JPG")
        let original = Data("original photo bytes".utf8)
        try original.write(to: source)
        let item = Self.item(source, size: Int64(original.count))
        let plan = try ExportWorker.makePlan(for: [item], in: fixture.destination, mode: .move)
        let replaced = replaceSource ? fixture.source : fixture.destination
        let retained = fixture.root.appendingPathComponent("Retained", isDirectory: true)
        let foreign = Data("foreign bytes".utf8)
        var injected = false
        let result = DurableFileIO.interceptingFoundationRenameForTesting({
            guard !injected else { return }
            injected = true
            do {
                try FileManager.default.moveItem(at: replaced, to: retained)
                try FileManager.default.createDirectory(at: replaced, withIntermediateDirectories: false)
                // A same-named foreign file is the worst case for a path move.
                try foreign.write(to: replaced.appendingPathComponent("PHOTO.JPG"))
            } catch { XCTFail("\(label): could not inject replacement: \(error)") }
        }) {
            ExportWorker.move(
                [item], to: fixture.destination, preparedPlan: plan,
                journalDirectory: fixture.journals, journalKind: .organizeSource,
                directorySyncPolicy: .allowUnsupported, renameStrategy: .foundation,
                progress: { _, _ in }
            )
        }
        XCTAssertTrue(injected, label)
        XCTAssertEqual(result.movedFiles, 0, label)
        XCTAssertEqual(result.failedPhotos, 1, label)
        _ = FileOperationJournal.recoverPendingOperations(directory: fixture.journals)
        // The original keeps its exact bytes in one findable place, and the
        // foreign file is never overwritten, removed, or adopted.
        let all = try fixture.regularFiles()
        let originals = all.filter { (try? Data(contentsOf: $0)) == original }
        let foreigners = all.filter { (try? Data(contentsOf: $0)) == foreign }
        XCTAssertEqual(originals.count, 1, "\(label): \(all.map(\.path))")
        XCTAssertEqual(foreigners.count, 1, "\(label): \(all.map(\.path))")
        if replaceSource {
            XCTAssertEqual(originals.first?.standardizedFileURL.path,
                           retained.appendingPathComponent("PHOTO.JPG").standardizedFileURL.path, label)
        }
        // Any journal left behind stays retryable rather than silently resolved.
        if FileOperationJournal.hasPendingOperations(directory: fixture.journals) {
            let again = FileOperationJournal.recoverPendingOperations(directory: fixture.journals)
            XCTAssertGreaterThan(again.unresolvedOperations, 0, label)
        }
        print("AUD-05 \(label): files=\(all.map { $0.path.replacingOccurrences(of: fixture.root.path, with: "") }) pending=\(FileOperationJournal.hasPendingOperations(directory: fixture.journals))")
    }

    // MARK: Helpers

    private static func item(_ url: URL, size: Int64) -> PhotoItem {
        PhotoItem(id: url.lastPathComponent, primaryURL: url, pairedURL: nil,
            captureDate: nil, cameraModel: nil, lensModel: nil,
            fileSize: size, rating: .yes)
    }

    static func patternedData(count: Int) -> Data {
        var data = Data(count: count)
        data.withUnsafeMutableBytes { buffer in
            for index in 0..<count { buffer[index] = UInt8(truncatingIfNeeded: index &* 31 &+ index >> 13) }
        }
        return data
    }

    static func digest(_ url: URL) throws -> Data {
        Data(SHA256.hash(data: try Data(contentsOf: url)))
    }

    private func setXattr(_ name: String, _ value: Data, on url: URL) throws {
        let result = value.withUnsafeBytes {
            setxattr(url.path, name, $0.baseAddress, value.count, 0, XATTR_NOFOLLOW)
        }
        guard result == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    private func setACL(_ text: String, on url: URL) throws {
        guard let acl = acl_from_text(text) else { throw POSIXError(.EINVAL) }
        defer { acl_free(UnsafeMutableRawPointer(acl)) }
        guard acl_set_file(url.path, ACL_TYPE_EXTENDED, acl) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    /// Owner, permissions, flags, size, dates, ACL and every extended attribute.
    private func everything(about url: URL) throws -> [String: String] {
        var status = stat()
        guard lstat(url.path, &status) == 0 else { throw POSIXError(.EIO) }
        var result = [
            "owner": "\(status.st_uid):\(status.st_gid)", "mode": String(status.st_mode, radix: 8),
            "flags": "\(status.st_flags)", "size": "\(status.st_size)", "links": "\(status.st_nlink)",
            "modified": "\(status.st_mtimespec)", "created": "\(status.st_birthtimespec)",
        ]
        if let acl = acl_get_file(url.path, ACL_TYPE_EXTENDED) {
            defer { acl_free(UnsafeMutableRawPointer(acl)) }
            let text = acl_to_text(acl, nil)
            result["acl"] = text.map { String(cString: $0) }
            acl_free(text)
        }
        let size = listxattr(url.path, nil, 0, XATTR_NOFOLLOW)
        var names = [CChar](repeating: 0, count: max(size, 0))
        guard size >= 0, listxattr(url.path, &names, size, XATTR_NOFOLLOW) == size else { throw POSIXError(.EIO) }
        for name in names.split(separator: 0) {
            let name = String(decoding: name.map(UInt8.init(bitPattern:)), as: UTF8.self)
            result[name] = try xattr(name, of: url).base64EncodedString()
        }
        return result
    }

    private func xattr(_ name: String, of url: URL) throws -> Data {
        let size = getxattr(url.path, name, nil, 0, 0, XATTR_NOFOLLOW)
        guard size >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        var data = Data(count: size)
        let read = data.withUnsafeMutableBytes {
            getxattr(url.path, name, $0.baseAddress, size, 0, XATTR_NOFOLLOW)
        }
        guard read == size else { throw POSIXError(.EIO) }
        return data
    }
}

private struct Fixture {
    let root: URL
    let source: URL
    let destination: URL
    let journals: URL

    init(named name: String, base: URL = FileManager.default.temporaryDirectory) throws {
        root = base.appendingPathComponent("LouppeTransfer-\(name)-\(UUID().uuidString)", isDirectory: true)
        source = root.appendingPathComponent("Source", isDirectory: true)
        destination = root.appendingPathComponent("Destination", isDirectory: true)
        // Journals stay on the local volume, as in production.
        journals = FileManager.default.temporaryDirectory
            .appendingPathComponent("LouppeTransferJournals-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
    }

    func remove() {
        try? FileManager.default.removeItem(at: root)
        try? FileManager.default.removeItem(at: journals)
    }

    func regularFiles() throws -> [URL] {
        let enumerator = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: [.isRegularFileKey], options: []
        )
        return (enumerator?.allObjects as? [URL] ?? []).filter {
            (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
                && !$0.lastPathComponent.hasPrefix("._")
        }
    }

    private var journalMarker: String { "/" + journals.lastPathComponent + "/" }
    private var destinationMarker: String { "/" + root.lastPathComponent + "/Destination" }

    /// J = journal, T = temporary media file, D and S = destination and source
    /// directory; + full sync, ~ barrier, ! refused full sync, - plain fsync;
    /// f = file, d = directory.
    func classify(_ event: DurableFileIO.SyncEventForTesting) -> String? {
        let kind: String
        if (event.path + "/").contains(journalMarker) {
            kind = "J"
        } else if event.path.contains(destinationMarker) {
            kind = event.isDirectory ? "D" : "T"
        } else if event.path.hasSuffix("/" + root.lastPathComponent + "/Source") {
            kind = "S"
        } else {
            return nil
        }
        let flush = switch event.kind {
        case .plain: "-"
        case .barrier: "~"
        case .full: "+"
        case .refused: "!"
        }
        return kind + flush + (event.isDirectory ? "d" : "f")
    }
}

private enum BatchFailure: CaseIterable {
    case startedRecord, originalChanged, stagedRecord, nameTaken, completedRecord
    /// A job can't go on without its safety record.
    var endsJob: Bool { self != .originalChanged && self != .nameTaken }
}

/// Breaks one file at the flush where its phase is about to begin.
private final class BatchFailureInjector: @unchecked Sendable {
    let failure: BatchFailure, file: Int, name: String, fixture: Fixture
    private(set) var fired = false

    init(_ failure: BatchFailure, file: Int, name: String, fixture: Fixture) {
        self.failure = failure
        self.file = file
        self.name = name
        self.fixture = fixture
    }

    func poll() {
        guard !fired else { return }
        let files = FileManager.default
        let target = fixture.destination.appendingPathComponent(name)
        let isCopied = ((try? files.contentsOfDirectory(atPath: fixture.destination.path)) ?? [])
            .contains { $0.hasSuffix("-\(file).partial") }
        switch failure {
        case .originalChanged:
            fired = chmod(fixture.source.appendingPathComponent(name).path, 0o600) == 0
        case .nameTaken: fired = files.createFile(atPath: target.path, contents: Data("foreign".utf8))
        case .startedRecord: fired = blockRecord()
        case .stagedRecord: if isCopied { fired = blockRecord() }
        case .completedRecord: if files.fileExists(atPath: target.path) { fired = blockRecord() }
        }
    }

    /// A folder in the record's place: the record can't be named, before or after.
    private func blockRecord() -> Bool {
        let files = FileManager.default
        guard let operation = try? files.contentsOfDirectory(at: fixture.journals, includingPropertiesForKeys: nil)
            .first(where: { ["creating", "operation"].contains($0.pathExtension) }) else { return false }
        let record = operation.appendingPathComponent("steps").appendingPathComponent(String(format: "%08d.json", file))
        unlink(record.path)
        return (try? files.createDirectory(at: record.appendingPathComponent("x"), withIntermediateDirectories: true)) != nil
    }
}

private final class SyncLog: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [DurableFileIO.SyncEventForTesting] = []
    var events: [DurableFileIO.SyncEventForTesting] { lock.withLock { stored } }
    func record(_ event: DurableFileIO.SyncEventForTesting) { lock.withLock { stored.append(event) } }
}

private final class ProgressRecorder: @unchecked Sendable {
    struct Value: Equatable { let completed: Int64; let total: Int64 }
    private let lock = NSLock()
    private var stored: [Value] = []
    var values: [Value] { lock.withLock { stored } }
    func record(completed: Int64, total: Int64) {
        lock.withLock { stored.append(.init(completed: completed, total: total)) }
    }
}

/// Disposable images mounted under one /private/tmp folder; never other disks.
final class DisposableImages {
    let base: URL
    private var mounts: [URL] = []

    init(named name: String) throws {
        base = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
            .appendingPathComponent("LouppeImages-\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    }

    func attachNew(megabytes: Int, fileSystem: String, name: String) throws -> URL {
        let image = base.appendingPathComponent("\(name).dmg")
        var arguments = ["create", "-quiet", "-size", "\(megabytes)m", "-fs", fileSystem, "-volname", name]
        if fileSystem == "ExFAT" { arguments += ["-layout", "MBRSPUD"] }
        try run(arguments + [image.path])
        let mount = base.appendingPathComponent("mnt-\(name)", isDirectory: true)
        try run(["attach", "-quiet", "-nobrowse", "-noautoopen", "-mountpoint", mount.path, image.path])
        mounts.append(mount)
        return mount
    }

    /// A FAT image with names macOS can list but not open, which it refuses to
    /// create: every `#` in the long names `populate` writes becomes an
    /// unpaired UTF-16 surrogate, as a Windows program can store. A long name's
    /// checksum covers only the short name, so the image stays valid.
    /// Reattached read-only: such a name can't be opened, moved or removed.
    func attachFATWithUnpairedSurrogates(name: String, populate: (URL) throws -> Void) throws -> URL {
        let mount = try attachNew(megabytes: 4, fileSystem: "MS-DOS", name: name)
        try populate(mount)
        try detach(mount)
        let image = base.appendingPathComponent("\(name).dmg")
        var bytes = [UInt8](try Data(contentsOf: image))
        let unitOffsets = Array(stride(from: 1, to: 11, by: 2)) + Array(stride(from: 14, to: 26, by: 2)) + [28, 30]
        var patched = 0
        for entry in stride(from: 0, through: bytes.count - 32, by: 32)
        where bytes[entry + 11] == 0x0F && bytes[entry + 12] == 0 && bytes[entry + 26] == 0 && bytes[entry + 27] == 0 {
            for unit in unitOffsets where bytes[entry + unit] == UInt8(ascii: "#") && bytes[entry + unit + 1] == 0 {
                bytes[entry + unit] = 0x00
                bytes[entry + unit + 1] = 0xD8
                patched += 1
            }
        }
        _ = try XCTUnwrap(patched > 0 ? patched : nil, "no long name to patch")
        try Data(bytes).write(to: image)
        try run(["attach", "-quiet", "-readonly", "-nobrowse", "-noautoopen", "-mountpoint", mount.path, image.path])
        mounts.append(mount)
        return mount
    }

    func detach(_ mount: URL) throws {
        var detached = false
        for _ in 0..<3 where !detached {
            detached = (try? run(["detach", "-quiet", mount.path])) != nil
            if !detached { Thread.sleep(forTimeInterval: 0.5) }
        }
        if !detached { try run(["detach", "-quiet", "-force", mount.path]) }
        mounts.removeAll { $0 == mount }
    }

    func cleanUp() {
        for mount in mounts { try? detach(mount) }
        try? FileManager.default.removeItem(at: base)
    }

    private func run(_ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw NSError(domain: "DisposableImages", code: Int(process.terminationStatus),
                userInfo: [NSLocalizedDescriptionKey: "hdiutil \(arguments.first ?? "") failed"])
        }
    }
}
