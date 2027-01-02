import XCTest
import CryptoKit
import Darwin
@testable import Louppe

@MainActor
final class SessionRatingRecoveryTests: XCTestCase {
    private struct Fixture {
        let root: URL
        let photos: URL
        let backups: URL
        var a: URL { photos.appendingPathComponent("A.png") }
        var sidecar: URL { photos.appendingPathComponent(SessionConstants.sidecarName) }
    }

    private func fixture() throws -> Fixture {
        let root = URL(fileURLWithPath: "/private/tmp/Louppe-Recovery-\(UUID())")
        let photos = root.appendingPathComponent("Photos")
        try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
        let fixture = Fixture(root: root, photos: photos, backups: root.appendingPathComponent("Backups"))
        let source = URL(fileURLWithPath: "Packaging/AppIcon/AppIcon.iconset/icon_32x32.png")
        try Data(contentsOf: source).write(to: fixture.a)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return fixture
    }

    private func hash(_ url: URL) throws -> String {
        SHA256.hash(data: try Data(contentsOf: url)).map { String(format: "%02x", $0) }.joined()
    }

    private func entry(_ url: URL, name: String = "A.png", rating: Rating = .no,
                       fingerprint: Bool = false) throws -> SessionEntry {
        SessionEntry(filename: name, pairedFilename: nil, rating: rating.rawValue,
                     ratedAt: rating == .undecided ? nil : Date(timeIntervalSince1970: 123),
                     stars: rating == .undecided ? nil : .four,
                     colorLabel: rating == .undecided ? nil : .purple,
                     fileIdentity: try FileOperationJournal.captureIdentity(at: url),
                     contentSHA256: fingerprint ? try hash(url) : nil)
    }

    private func save(_ entries: [SessionEntry], fixture: Fixture,
                      records: [SessionRecoveryEntry]? = nil, version: Int = 7) async throws {
        let result = await SessionPersistence(backupDirectory: fixture.backups).save(
            SessionFile(version: version, sourcePath: fixture.photos.path, scannedAt: Date(),
                        entries: entries, fileIDEncoding: .percentEncodedFileSystemPath,
                        recoveryEntries: records), for: fixture.photos, sequence: 1)
        XCTAssertEqual(result, .savedToSidecar)
    }

    private func replace(_ fixture: Fixture, changed: Bool = false) throws {
        let bytes = try Data(contentsOf: fixture.a)
        try FileManager.default.moveItem(at: fixture.a, to: fixture.root.appendingPathComponent("Original.png"))
        if changed {
            try Data(contentsOf: URL(fileURLWithPath: "Packaging/AppIcon/AppIcon.iconset/icon_16x16.png")).write(to: fixture.a)
        } else { try bytes.write(to: fixture.a) }
    }

    private func store(_ fixture: Fixture) -> SessionStore {
        SessionStore(persistence: SessionPersistence(backupDirectory: fixture.backups))
    }

    private func wait(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(8))
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(condition(), file: file, line: line)
    }

    private func ready(_ store: SessionStore) async throws {
        try await wait { if case .ready = store.phase { return true }; return false }
    }

    private func finished(_ store: SessionStore) async throws {
        try await wait { store.sessionContentCheck == .finished }
        _ = await store.saveSessionForTermination()
        _ = await store.waitForPersistenceIdleForTesting()
    }

    private func read(_ fixture: Fixture) throws -> SessionFile {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(SessionFile.self, from: Data(contentsOf: fixture.sidecar))
    }

    func testMetadataOnlyChangeRefreshesProofAfterReadyAtMeasuredCost() throws {
        let f = try fixture()
        let handle = try FileHandle(forWritingTo: f.a)
        let chunk = Data(repeating: 42, count: 1_048_576)
        let megabytes = Int(ProcessInfo.processInfo.environment["LOUPPE_VERIFY_HASH_MB"] ?? "1") ?? 1
        for _ in 0..<megabytes { try handle.write(contentsOf: chunk) }
        try handle.truncate(atOffset: UInt64(megabytes * chunk.count))
        try handle.close()
        let old = try entry(f.a, fingerprint: true)
        let result = f.a.withUnsafeFileSystemRepresentation { path in
            setxattr(path!, "com.louppe.disposable-verification", "tag", 3, 0, 0)
        }
        XCTAssertEqual(result, 0)
        let fresh = try FileOperationJournal.captureIdentity(at: f.a)
        XCTAssertNotEqual(fresh.statusChangeTime, old.fileIdentity?.statusChangeTime)
        let file = PhotoFile(id: "A.png", url: f.a, captureDate: nil, cameraModel: nil, lensModel: nil,
            fileSize: fresh.logicalSize ?? 0, scannedIdentity: fresh)
        let snapshot = SessionFile(version: 7, sourcePath: f.photos.path, scannedAt: Date(),
            entries: [old], fileIDEncoding: .percentEncodedFileSystemPath)
        let restored = try SessionOpeningRestoration.prepare(scanned: [PhotoItem(primaryFile: file)],
            url: f.photos, persistenceResult: .init(session: snapshot, origin: nil, problems: []),
            replaceSavedSession: false)
        XCTAssertTrue(restored.sessionContentProofs.isEmpty)
        XCTAssertEqual(restored.items.first?.rating, .no, "Physical-file decisions restore without hashing")
        let start = ProcessInfo.processInfo.systemUptime
        let proof = try SessionContentVerifier.verify(file)
        print("R15 metadata-only fingerprint refresh: \(megabytes) MiB in \(ProcessInfo.processInfo.systemUptime - start) s")
        XCTAssertEqual(proof.sha256, old.contentSHA256)
    }

    func testOpeningReusesUnchangedProofAcrossUUIDRemount() throws {
        let f = try fixture()
        let old = try entry(f.a, fingerprint: true)
        let saved = try XCTUnwrap(old.fileIdentity)
        let volumeUUID = try XCTUnwrap(saved.volumeUUIDString)
        for remounted in [false, true] {
            let identity = FileOperationJournal.FileIdentity(
                volumeRootPath: remounted ? "/Volumes/Remounted" : saved.volumeRootPath,
                volumeUUIDString: volumeUUID,
                systemNumber: remounted ? saved.systemNumber &+ 1 : saved.systemNumber,
                fileNumber: saved.fileNumber, logicalSize: saved.logicalSize,
                modificationTime: saved.modificationTime, statusChangeTime: saved.statusChangeTime,
                birthTime: saved.birthTime)
            let file = PhotoFile(id: "A.png", url: f.a, captureDate: nil, cameraModel: nil,
                                 lensModel: nil, fileSize: saved.logicalSize ?? 0, scannedIdentity: identity)
            let snapshot = SessionFile(version: 7, sourcePath: f.photos.path, scannedAt: Date(),
                                       entries: [old], fileIDEncoding: .percentEncodedFileSystemPath)
            let restored = try SessionOpeningRestoration.prepare(scanned: [PhotoItem(primaryFile: file)],
                url: f.photos, persistenceResult: .init(session: snapshot, origin: nil, problems: []),
                replaceSavedSession: false)
            XCTAssertEqual(restored.sessionContentProofs[file.id]?.sha256, old.contentSHA256)
            XCTAssertEqual(restored.sessionContentProofs[file.id]?.identity, identity)
        }
    }

    func testInPlaceRewriteWithRestoredMtimeRequiresFreshFingerprint() async throws {
        let f = try fixture()
        // A trailing byte leaves the PNG usable while making equal-length A/B revisions.
        var original = try Data(contentsOf: f.a)
        original.append(0)
        try original.write(to: f.a)
        let old = try entry(f.a, fingerprint: true)
        let oldIdentity = try XCTUnwrap(old.fileIdentity)
        let mtime = try XCTUnwrap(oldIdentity.modificationTime)
        try await save([old], fixture: f)

        let handle = try FileHandle(forWritingTo: f.a)
        try handle.seek(toOffset: UInt64(original.count - 1))
        try handle.write(contentsOf: Data([1]))
        try handle.close()
        var times = [timespec(tv_sec: 0, tv_nsec: Int(UTIME_OMIT)),
                     timespec(tv_sec: Int(mtime.seconds), tv_nsec: Int(mtime.nanoseconds))]
        XCTAssertEqual(utimensat(AT_FDCWD, f.a.path, &times, 0), 0)
        let freshIdentity = try FileOperationJournal.captureIdentity(at: f.a)
        XCTAssertTrue(SessionRatingIndex.persistedIdentityMatches(expected: oldIdentity, actual: freshIdentity))
        XCTAssertNotEqual(oldIdentity.statusChangeTime, freshIdentity.statusChangeTime)
        let freshDigest = try hash(f.a)
        XCTAssertNotEqual(freshDigest, old.contentSHA256)

        let counter = ReadCounter()
        let session = SessionStore(persistence: SessionPersistence(backupDirectory: f.backups),
            sessionContentVerification: { file, proof in
                await counter.record()
                XCTAssertNil(proof, "A different physical revision cannot reuse the saved digest")
                return try SessionContentVerifier.verify(file, knownProof: proof)
            })
        session.openFolder(f.photos)
        try await ready(session)
        try await finished(session)
        XCTAssertEqual(session.items.first?.rating, .no, "Rename-compatible decision restoration is unchanged")
        let reads = await counter.count
        XCTAssertEqual(reads, 1, "The restored reviewed file must queue a fresh fingerprint")
        session.rate(.yes, at: 0)
        try await finished(session)
        XCTAssertEqual(try read(f).entries.first?.contentSHA256, freshDigest)
        XCTAssertEqual(try read(f).entries.first?.rating, "yes")

        try FileManager.default.moveItem(at: f.a, to: f.root.appendingPathComponent("RevisionB.png"))
        try original.write(to: f.a)
        let reopen = store(f)
        reopen.openFolder(f.photos)
        try await ready(reopen)
        try await finished(reopen)
        XCTAssertEqual(reopen.items.first?.rating, .undecided, "An A copy cannot inherit B's new decision")
        XCTAssertEqual(reopen.automaticallyRestoredSessionFiles, 0)
        XCTAssertEqual(reopen.pendingSessionRecoveryEntries.first?.entry.rating, "yes")
    }

    func testIdenticalCopyRestoresAllMetadataAndRetainsHistory() async throws {
        let f = try fixture()
        let old = try entry(f.a, fingerprint: true)
        let bytes = try hash(f.a)
        try await save([old], fixture: f)
        try replace(f)
        let session = store(f)
        session.openFolder(f.photos)
        try await ready(session)
        try await finished(session)
        XCTAssertEqual(session.items.first?.rating, .no)
        XCTAssertEqual(session.items.first?.primaryFile.starRating, .four)
        XCTAssertEqual(session.items.first?.primaryFile.colorLabel, .purple)
        XCTAssertEqual(session.automaticallyRestoredSessionFiles, 1)
        XCTAssertTrue(session.pendingSessionRecoveryEntries.isEmpty)
        let saved = try read(f)
        XCTAssertEqual(saved.entries.first?.contentSHA256, bytes)
        XCTAssertEqual(saved.recoveryEntries?.first?.entry.fileIdentity, old.fileIdentity)
        XCTAssertEqual(saved.recoveryEntries?.first?.resolvedFileID, "A.png")
        XCTAssertEqual(try hash(f.a), bytes)

        // The same with a name that an earlier opening spelled in the other
        // Unicode form, and when that opening left an unmarked second entry.
        let scannedName = "Cafe%CC%81.png", otherName = "Caf%C3%A9.png"
        for hasSecondEntry in [false, true] {
            let f = try fixture()
            let photo = f.photos.appendingPathComponent("Cafe\u{301}.png")
            let old = try entry(f.a, name: hasSecondEntry ? scannedName : otherName, fingerprint: true)
            try replace(f)
            try FileManager.default.moveItem(at: f.a, to: photo)
            try await save([old] + (hasSecondEntry ? [entry(photo, name: otherName, rating: .undecided)] : []), fixture: f)
            let session = store(f)
            session.openFolder(f.photos)
            try await ready(session)
            try await finished(session)
            XCTAssertEqual(session.items.map(\.id), [scannedName])
            XCTAssertEqual(session.items.first?.rating, .no)
            XCTAssertEqual(session.items.first?.primaryFile.starRating, .four)
            XCTAssertEqual(try read(f).entries.map(\.filename), [scannedName])
            XCTAssertEqual(try read(f).entries.first?.rating, "no")
        }
    }

    /// Some volumes hold é as one character and e with an accent as two files.
    /// APFS can't, so the scanned files are made up. Neither takes the other's marks.
    func testFilesThatDifferOnlyInUnicodeFormKeepTheirOwnMarks() throws {
        let captured = try FileOperationJournal.captureIdentity(at: try fixture().a)
        func identity(_ number: UInt64, date: Int64?) -> FileOperationJournal.FileIdentity {
            .init(volumeRootPath: captured.volumeRootPath, volumeUUIDString: captured.volumeUUIDString,
                  systemNumber: captured.systemNumber, fileNumber: number, logicalSize: 1,
                  modificationTime: .init(seconds: date ?? Int64(number), nanoseconds: 0),
                  statusChangeTime: captured.statusChangeTime, birthTime: captured.birthTime)
        }
        func opened(_ files: [(String, UInt64)], saved: [(String, UInt64, Rating)],
                    date: Int64? = nil) throws -> SessionOpeningRestoration {
            try SessionOpeningRestoration.prepare(
                scanned: files.map { PhotoItem(primaryFile: PhotoFile(
                    id: $0.0, url: URL(fileURLWithPath: "/Photos/A.png"), captureDate: nil, cameraModel: nil,
                    lensModel: nil, fileSize: 1, scannedIdentity: identity($0.1, date: date))) },
                url: URL(fileURLWithPath: "/Photos"),
                persistenceResult: .init(session: SessionFile(
                    version: 7, sourcePath: "/Photos", scannedAt: Date(),
                    entries: saved.map { SessionEntry(
                        filename: $0.0, rating: $0.2.rawValue, ratedAt: $0.2 == .undecided ? nil : Date(),
                        fileIdentity: identity($0.1, date: date)) },
                    fileIDEncoding: .percentEncodedFileSystemPath), origin: nil, problems: []),
                replaceSavedSession: false)
        }
        let one = "%C3%A9t%C3%A9.png", two = "e%CC%81te%CC%81.png", mixed = "%C3%A9te%CC%81.png"

        let unchanged = try opened([(one, 1), (two, 2)], saved: [(one, 1, .yes), (two, 2, .no)])
        XCTAssertEqual(unchanged.items.map(\.rating), [.yes, .no])
        let replaced = try opened([(one, 3), (two, 4)], saved: [(one, 1, .yes), (two, 2, .no)])
        XCTAssertEqual(replaced.items.map(\.rating), [.undecided, .undecided])
        XCTAssertEqual(replaced.sessionRecoveryEntries.map(\.entry.filename), [one, two])
        // One of the two is gone for now: its No waits for it.
        let oneGone = try opened([(one, 1)], saved: [(one, 1, .undecided), (two, 2, .no)])
        XCTAssertEqual(oneGone.items.map(\.rating), [.undecided])
        XCTAssertEqual(oneGone.retainedMissingSessionEntries.map(\.filename), [two])
        // The other file is gone and this one took its spelling. The same date
        // doesn't make it the photo that was marked No.
        let renamed = try opened([(two, 1)], saved: [(one, 1, .undecided), (two, 2, .no)], date: 5)
        XCTAssertEqual(renamed.items.map(\.rating), [.undecided])
        XCTAssertEqual(renamed.sessionRecoveryEntries.map(\.entry.filename), [two])
        // Two files, or two entries, that a third spelling could mean.
        for (files, saved) in [([(one, 3), (two, 4)], [(mixed, 1, Rating.no)]),
                               ([(one, 3)], [(mixed, 1, .no), (two, 2, .no)])] as [([(String, UInt64)], [(String, UInt64, Rating)])] {
            let unclear = try opened(files, saved: saved)
            XCTAssertTrue(unclear.items.allSatisfy { $0.rating == .undecided })
            XCTAssertEqual(unclear.retainedMissingSessionEntries.map(\.filename)
                           + unclear.sessionRecoveryEntries.map(\.entry.filename), saved.map(\.0))
        }
    }

    /// An edit or a new export under the same name keeps what is tedious to set
    /// again. Clean Up deletes by No, so Yes and No need the same photo.
    func testStarsAndColorFollowAChangedFileAndItsDecisionWaitsForTheOriginal() async throws {
        for fingerprint in [false, true] {
            let f = try fixture()
            var old = try entry(f.a, fingerprint: fingerprint)
            old.ratedAt = Date()
            try await save([old], fixture: f, version: fingerprint ? 7 : 6)
            try replace(f, changed: true)
            for _ in 0..<2 {
                let session = store(f)
                session.openFolder(f.photos)
                try await ready(session)
                let views = FollowedValues(session)
                defer { views.close() }
                try await finished(session)
                try await views.assertCurrent(after: "carried stars")
                XCTAssertEqual(session.items.first?.rating, .undecided)
                XCTAssertEqual(session.items.first?.primaryFile.starRating, .four)
                XCTAssertEqual(session.items.first?.primaryFile.colorLabel, .purple)
                session.cleanUpScope = .all
                XCTAssertFalse(session.hasCleanUpTargets(for: .trashNo))
                assertCleanUpAvailabilityMatchesFresh(session)
                XCTAssertEqual(try read(f).entries.first?.stars, .four)
                XCTAssertEqual(try read(f).recoveryEntries?.map(\.entry.rating), ["no"])
            }
            try FileManager.default.moveItem(at: f.root.appendingPathComponent("Original.png"),
                                             to: f.photos.appendingPathComponent("Back.png"))
            let session = store(f)
            session.openFolder(f.photos)
            try await ready(session)
            try await finished(session)
            XCTAssertEqual(session.items.first { $0.id == "Back.png" }?.rating, .no)
            XCTAssertEqual(session.items.first { $0.id == "A.png" }?.rating, .undecided)
        }
    }

    /// Writing a location or caption into a photo keeps its modification date.
    func testDetailsWrittenIntoAPhotoKeepAllItsMarks() async throws {
        let f = try fixture()
        let old = try entry(f.a, fingerprint: true)
        let date = try XCTUnwrap(old.fileIdentity?.modificationTime)
        try await save([old], fixture: f)
        try replace(f, changed: true)
        try setDate(date, of: f.a)
        let session = store(f)
        session.openFolder(f.photos)
        try await ready(session)
        try await finished(session)
        XCTAssertEqual(session.items.first?.rating, .no)
        XCTAssertEqual(session.items.first?.primaryFile.starRating, .four)
        XCTAssertTrue(session.sessionRecoveryEntries.isEmpty)
        XCTAssertEqual(try read(f).entries.first?.contentSHA256, try hash(f.a))
    }

    /// Renumbered photos of one second: the date fits, but it's another frame.
    func testANoNeverMovesToAnotherPhotoWithTheSameDate() async throws {
        let f = try fixture()
        let old = try entry(f.a, fingerprint: true)
        let date = try XCTUnwrap(old.fileIdentity?.modificationTime)
        try await save([old], fixture: f)
        try replace(f, changed: true)
        try setDate(date, of: f.a)
        let b = f.photos.appendingPathComponent("B.png")
        try Data(contentsOf: f.root.appendingPathComponent("Original.png")).write(to: b)
        try setDate(date, of: b)
        let session = store(f)
        session.openFolder(f.photos)
        try await ready(session)
        try await finished(session)
        XCTAssertEqual(session.items.first { $0.id == "A.png" }?.rating, .undecided)
        XCTAssertEqual(session.items.first { $0.id == "A.png" }?.primaryFile.starRating, .four)
        XCTAssertEqual(session.pendingSessionRecoveryEntries.map(\.entry.rating), ["no"])
    }

    /// The subfolder's own session has the newer decision for a rewritten photo.
    func testANewerYesInASubfolderBeatsAnOlderNoAfterARewrite() async throws {
        let f = try fixture()
        let day = f.photos.appendingPathComponent("Day")
        try FileManager.default.createDirectory(at: day, withIntermediateDirectories: true)
        let photo = day.appendingPathComponent("A.png")
        try FileManager.default.moveItem(at: f.a, to: photo)
        let no = try entry(photo, name: "Day/A.png")
        let date = try XCTUnwrap(no.fileIdentity?.modificationTime)
        // Rewritten once before the Yes and once after it.
        try (Data(contentsOf: photo) + Data([0])).write(to: photo, options: .atomic)
        try setDate(date, of: photo)
        var yes = try entry(photo, rating: .yes)
        yes.ratedAt = Date(timeIntervalSince1970: 456)
        try await save([no], fixture: f)
        try await save([yes], fixture: Fixture(root: f.root, photos: day, backups: f.backups))
        try Data(contentsOf: URL(fileURLWithPath: "Packaging/AppIcon/AppIcon.iconset/icon_16x16.png"))
            .write(to: photo, options: .atomic)
        try setDate(date, of: photo)
        let session = store(f)
        session.openFolder(f.photos)
        try await ready(session)
        try await finished(session)
        XCTAssertEqual(session.items.first?.rating, .yes)
    }

    private func setDate(_ date: FileOperationJournal.FileIdentity.Timestamp, of url: URL) throws {
        var times = [timespec(tv_sec: 0, tv_nsec: Int(UTIME_OMIT)),
                     timespec(tv_sec: Int(date.seconds), tv_nsec: Int(date.nanoseconds))]
        XCTAssertEqual(utimensat(AT_FDCWD, url.path, &times, 0), 0)
    }

    func testANewPhotoWithAReusedCameraNameGetsNoMarks() throws {
        let f = try fixture()
        var old = try entry(f.a)
        old.ratedAt = Date(timeIntervalSince1970: 1_800_000_000)
        func carries(_ path: String, taken: TimeInterval?,
                     source: CaptureDateEvidence.Source = .exifOriginal) -> Bool {
            SessionRecoveryPolicy.carriesStarsAndColor(old, to: PhotoFile(
                id: "A.png", url: URL(fileURLWithPath: path),
                captureDate: nil,
                captureDateEvidence: taken.map {
                    CaptureDateEvidence(date: Date(timeIntervalSince1970: 1_800_000_000 + $0), source: source)
                },
                cameraModel: nil, lensModel: nil, fileSize: 1))
        }
        XCTAssertTrue(carries("/Photos/A.png", taken: -60))
        XCTAssertTrue(carries("/Photos/A.png", taken: nil))
        XCTAssertFalse(carries("/Photos/A.png", taken: 90_000))
        XCTAssertTrue(carries("/Photos/A.png", taken: 90_000, source: .fileCreation), "A new export")
        XCTAssertFalse(carries("/Volumes/CARD/DCIM/100_FUJI/A.png", taken: -60))
    }

    func testAClearedMarkLeavesNoHistoryAndSettlesOlderMarks() throws {
        let f = try fixture()
        let old = SessionRecoveryEntry(entry: try entry(f.a))
        var cleared = SessionRecoveryEntry(entry: try entry(f.a, rating: .undecided))
        cleared.entry.ratedAt = Date()
        let other = SessionRecoveryEntry(entry: try entry(f.a, name: "B.png"))
        let kept = SessionRecoveryPolicy.withoutCleared([old, other, cleared])
        XCTAssertEqual(kept.map(\.id), [old.id, other.id])
        XCTAssertEqual(kept.map(\.resolvedFileID), ["A.png", nil])
        XCTAssertEqual(SessionRecoveryPolicy.withoutCleared([cleared, old]).map(\.resolvedFileID), [nil])
        let neverMarked = SessionRecoveryEntry(entry: try entry(f.a, rating: .undecided))
        XCTAssertEqual(SessionRecoveryPolicy.withoutCleared([old, neverMarked]).map(\.resolvedFileID), [nil])
    }

    func testUnratedReplacementNeedsNoAttentionAndVerifiedRatingsSurvive() async throws {
        let f = try fixture()
        let b = f.photos.appendingPathComponent("B.png")
        try Data(contentsOf: f.a).write(to: b)
        try await save([entry(f.a, rating: .undecided), entry(b, name: "B.png", rating: .yes)], fixture: f)
        try replace(f)
        let session = store(f)
        session.openFolder(f.photos)
        try await ready(session)
        try await finished(session)
        XCTAssertTrue(session.pendingSessionRecoveryEntries.isEmpty)
        XCTAssertNil(session.scanError)
        XCTAssertEqual(session.items.first { $0.id == "A.png" }?.rating, .undecided)
        XCTAssertEqual(session.items.first { $0.id == "B.png" }?.rating, .yes)
    }

    func testAlreadySavedCurrentProofStillRecoversPendingOldDecision() async throws {
        let f = try fixture()
        let old = try entry(f.a, fingerprint: true)
        try replace(f)
        try await save([entry(f.a, rating: .undecided, fingerprint: true)], fixture: f,
                       records: [SessionRecoveryEntry(entry: old)])
        let session = store(f)
        session.openFolder(f.photos)
        try await ready(session)
        try await finished(session)
        XCTAssertEqual(session.items.first?.rating, .no)
        XCTAssertTrue(session.pendingSessionRecoveryEntries.isEmpty)
    }

    func testCurrentDecisionDuringBackgroundCheckIsNeverOverwritten() async throws {
        let f = try fixture()
        try await save([entry(f.a, fingerprint: true)], fixture: f)
        try replace(f)
        let gate = CheckGate()
        let session = SessionStore(persistence: SessionPersistence(backupDirectory: f.backups),
            sessionContentVerification: { file, proof in
                await gate.wait()
                return try SessionContentVerifier.verify(file, knownProof: proof)
            })
        session.openFolder(f.photos)
        try await ready(session)
        session.rate(.yes, at: 0)
        await gate.release()
        try await finished(session)
        XCTAssertEqual(session.items.first?.rating, .yes)
        XCTAssertEqual(session.pendingSessionRecoveryEntries.count, 1)
        _ = await session.saveSessionForTermination()
        XCTAssertEqual(try read(f).entries.first?.rating, "yes")
        XCTAssertEqual(try read(f).recoveryEntries?.first?.entry.rating, "no")
    }

    func testCanceledFolderCheckCannotRestoreIntoNextFolder() async throws {
        let f = try fixture()
        let next = try fixture()
        try await save([entry(f.a, fingerprint: true)], fixture: f)
        try replace(f)
        let gate = CheckGate()
        let session = SessionStore(persistence: SessionPersistence(backupDirectory: f.backups),
            sessionContentVerification: { file, proof in
                await gate.wait()
                return try SessionContentVerifier.verify(file, knownProof: proof)
            })
        session.openFolder(f.photos)
        try await ready(session)
        session.openFolder(next.photos)
        try await wait { session.sourceFolder?.standardizedFileURL == next.photos.standardizedFileURL && !session.items.isEmpty }
        XCTAssertEqual(session.sourceFolder?.standardizedFileURL, next.photos.standardizedFileURL)
        XCTAssertNil(session.persistenceWarning)
        XCTAssertNil(session.scanError)
        XCTAssertFalse(session.isSessionTransitioning)
        await gate.release()
        try await finished(session)
        XCTAssertEqual(session.items.first?.rating, .undecided)
        XCTAssertTrue(session.sessionRecoveryEntries.isEmpty)
        XCTAssertEqual(session.automaticallyRestoredSessionFiles, 0)
    }

    func testUnratedFolderDoesNotReadContentsAndNewDecisionGainsFingerprint() async throws {
        let f = try fixture()
        let counter = ReadCounter()
        let session = SessionStore(persistence: SessionPersistence(backupDirectory: f.backups),
            sessionContentVerification: { file, proof in
                await counter.record()
                return try SessionContentVerifier.verify(file, knownProof: proof)
            })
        session.openFolder(f.photos)
        try await ready(session)
        try await finished(session)
        let initialReads = await counter.count
        XCTAssertEqual(initialReads, 0)
        session.rate(.yes, at: 0)
        try await finished(session)
        let reviewedReads = await counter.count
        XCTAssertEqual(reviewedReads, 1)
        XCTAssertEqual(try read(f).entries.first?.contentSHA256, try hash(f.a))
    }

    func testPairedRecoveryKeepsIndependentDecisionsAndMixedCounts() async throws {
        let f = try fixture()
        let raw = f.photos.appendingPathComponent("PAIR.NEF")
        let jpeg = f.photos.appendingPathComponent("PAIR.JPG")
        let bytes = try Data(contentsOf: f.a)
        try bytes.write(to: raw)
        try bytes.write(to: jpeg)
        try await save([entry(raw, name: "PAIR.NEF", rating: .yes, fingerprint: true),
                        entry(jpeg, name: "PAIR.JPG", rating: .no)], fixture: f)
        try FileManager.default.moveItem(at: raw, to: f.root.appendingPathComponent("Original.NEF"))
        try bytes.write(to: raw)
        let session = store(f)
        session.setRawJPEGPairingMode(.together)
        session.openFolder(f.photos)
        try await ready(session)
        try await finished(session)
        assertCleanUpAvailabilityMatchesFresh(session)
        let pair = try XCTUnwrap(session.items.first { $0.pairedFile != nil })
        XCTAssertEqual(pair.primaryFile.rating, .yes)
        XCTAssertEqual(pair.pairedFile?.rating, .no)
        XCTAssertEqual(session.mixedCount, 1)
        XCTAssertEqual(try read(f).recoveryEntries?.first?.entry.rating, "yes")
    }

    /// An old paired session opens, splits, conflicts, regroups and reopens
    /// without either file losing its own decision.
    func testPairingModeKeepsEachFilesOwnRating() async throws {
        let f = try fixture()
        let bytes = try Data(contentsOf: f.a)
        try FileManager.default.removeItem(at: f.a)
        let files = ["SHOT.NEF", "SHOT.JPG"].map(f.photos.appendingPathComponent)
        for file in files { try bytes.write(to: file) }
        let rated = Date(timeIntervalSince1970: 1)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(SessionFile(version: 1, sourcePath: f.photos.path, scannedAt: rated, entries: [
            SessionEntry(filename: "SHOT.NEF", pairedFilename: "SHOT.JPG", rating: Rating.yes.rawValue, ratedAt: rated)
        ])).write(to: f.sidecar)
        func change(_ session: SessionStore, to mode: RawJPEGPairingMode, items: Int) async throws {
            session.setRawJPEGPairingMode(mode)
            guard case .ready = session.phase else { return XCTFail("the session must stay on screen") }
            try await wait { !session.isChangingRawJPEGPairingMode && session.items.count == items }
        }

        let session = store(f)
        session.setRawJPEGPairingMode(.together)
        session.openFolder(f.photos)
        try await ready(session)
        XCTAssertEqual(session.items.count, 1)
        XCTAssertFalse(session.isLegacySessionMigrationConfirmationPresented)
        XCTAssertTrue(session.items[0].metadataSnapshots.allSatisfy { $0.rating == .yes })

        try await change(session, to: .separate, items: 2)
        XCTAssertTrue(session.items.allSatisfy { $0.rating == .yes })
        session.toggleRating(at: try XCTUnwrap(session.items.firstIndex { $0.id == "SHOT.JPG" }))

        try await change(session, to: .together, items: 1)
        XCTAssertTrue(session.items[0].hasMixedRatings)
        session.cleanUpScope = .all
        XCTAssertFalse(session.hasCleanUpTargets(for: .trashNo), "a mixed pair is undecided work")
        XCTAssertFalse(session.hasCleanUpTargets(for: .keepOnlyYes))
        session.toggleRating(at: 0)
        XCTAssertTrue(session.items[0].metadataSnapshots.allSatisfy { $0.rating == .yes })
        session.undo()
        XCTAssertTrue(session.items[0].hasMixedRatings)
        _ = await session.saveSessionForTermination()
        let saved = try read(f)
        XCTAssertEqual(saved.version, SessionConstants.currentSchemaVersion)
        XCTAssertEqual(saved.fileIDEncoding, .percentEncodedFileSystemPath)

        let reopened = store(f)
        reopened.setRawJPEGPairingMode(.together)
        reopened.openFolder(f.photos)
        try await ready(reopened)
        XCTAssertEqual(reopened.items.count, 1)
        XCTAssertTrue(reopened.items[0].hasMixedRatings)
        try await change(reopened, to: .separate, items: 2)
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: reopened.items.map { ($0.id, $0.rating) }),
                       ["SHOT.NEF": .yes, "SHOT.JPG": .no])
        _ = await reopened.saveSessionForTermination()
        for file in files { XCTAssertEqual(try Data(contentsOf: file), bytes) }
    }

    func testClearAllDuringContentCheckKeepsTheExplicitClearAfterReopen() async throws {
        let f = try fixture()
        try await save([entry(f.a, fingerprint: true)], fixture: f)
        try replace(f)
        let gate = CheckGate()
        let session = SessionStore(persistence: SessionPersistence(backupDirectory: f.backups),
            sessionContentVerification: { file, proof in
                await gate.wait()
                return try SessionContentVerifier.verify(file, knownProof: proof)
            })
        session.openFolder(f.photos)
        try await ready(session)
        session.rate(.yes, at: 0)
        session.clearAllRatings()
        await gate.release()
        try await finished(session)
        XCTAssertEqual(session.items.first?.rating, .undecided)
        XCTAssertEqual(session.pendingSessionRecoveryEntries.count, 1)
        let reopen = store(f)
        reopen.openFolder(f.photos)
        try await ready(reopen)
        try await finished(reopen)
        XCTAssertEqual(reopen.items.first?.rating, .undecided)
        XCTAssertEqual(reopen.pendingSessionRecoveryEntries.count, 1)
    }

    func testUndoDuringContentCheckKeepsUndecidedAndRetainsHistoryAfterReopen() async throws {
        let f = try fixture()
        try await save([entry(f.a, fingerprint: true)], fixture: f)
        try replace(f)
        let gate = CheckGate()
        let session = SessionStore(persistence: SessionPersistence(backupDirectory: f.backups),
            sessionContentVerification: { file, proof in
                await gate.wait()
                return try SessionContentVerifier.verify(file, knownProof: proof)
            })
        session.openFolder(f.photos)
        try await ready(session)
        session.rate(.yes, at: 0)
        session.undo()
        await gate.release()
        try await finished(session)
        XCTAssertEqual(session.items.first?.rating, .undecided)
        XCTAssertNil(session.items.first?.ratedAt, "Undo retains the original metadata snapshot")
        XCTAssertEqual(session.sessionRecoveryEntries.first?.entry.rating, "no")
        let reopen = store(f)
        reopen.openFolder(f.photos)
        try await ready(reopen)
        try await finished(reopen)
        XCTAssertEqual(reopen.items.first?.rating, .undecided)
        XCTAssertEqual(reopen.sessionRecoveryEntries.first?.entry.rating, "no")
    }

    func testReturningPhysicalOriginalRecoversHistoryAfterRenameWithoutHashing() async throws {
        let f = try fixture()
        let old = try entry(f.a)
        let renamed = f.photos.appendingPathComponent("Renamed.png")
        try FileManager.default.moveItem(at: f.a, to: renamed)
        let b = f.photos.appendingPathComponent("B.png")
        try Data(contentsOf: renamed).write(to: b)
        try await save([entry(renamed, name: "Renamed.png", rating: .undecided),
                        entry(b, name: "B.png", rating: .undecided)], fixture: f,
                       records: [SessionRecoveryEntry(entry: old)])
        let counter = ReadCounter()
        let session = SessionStore(persistence: SessionPersistence(backupDirectory: f.backups),
            sessionContentVerification: { file, proof in
                await counter.record()
                return try SessionContentVerifier.verify(file, knownProof: proof)
            })
        session.openFolder(f.photos)
        try await ready(session)
        try await finished(session)
        XCTAssertEqual(session.items.first { $0.id == "Renamed.png" }?.rating, .no)
        XCTAssertEqual(session.items.first { $0.id == "B.png" }?.rating, .undecided)
        XCTAssertEqual(session.sessionRecoveryEntries.first?.resolvedFileID, "Renamed.png")
        let reads = await counter.count
        XCTAssertEqual(reads, 1, "Only the restored decision needs its later portable fingerprint")
    }

    func testReturningPhysicalOriginalWithItsOwnDecisionFinishesChecking() async throws {
        let f = try fixture()
        let old = try entry(f.a)
        let renamed = f.photos.appendingPathComponent("Renamed.png")
        try FileManager.default.moveItem(at: f.a, to: renamed)
        try await save([entry(renamed, name: "Renamed.png", rating: .yes)], fixture: f,
                       records: [SessionRecoveryEntry(entry: old)])
        let session = store(f)
        session.openFolder(f.photos)
        try await ready(session)
        // The newer decision keeps the record pending, so an identity check
        // alone would leave the file without a proof and queue it forever.
        try await finished(session)
        XCTAssertEqual(session.items.first?.rating, .yes)
        XCTAssertEqual(session.pendingSessionRecoveryEntries.count, 1)
        XCTAssertEqual(try read(f).entries.first?.contentSHA256, try hash(renamed))
    }

    func testVerifierRejectsReplacementAndSymlinkAndHashesEveryByte() throws {
        let f = try fixture()
        let file = PhotoFile(id: "A.png", url: f.a, captureDate: nil, cameraModel: nil,
                             lensModel: nil, fileSize: 1,
                             scannedIdentity: try FileOperationJournal.captureIdentity(at: f.a))
        XCTAssertEqual(try SessionContentVerifier.verify(file).sha256, try hash(f.a))
        try replace(f)
        XCTAssertThrowsError(try SessionContentVerifier.verify(file))
        try FileManager.default.removeItem(at: f.a)
        try FileManager.default.createSymbolicLink(at: f.a, withDestinationURL: f.root.appendingPathComponent("Original.png"))
        XCTAssertThrowsError(try SessionContentVerifier.verify(file))
    }

    func testMalformedProofAndDuplicateRecoveryIDsRejectSnapshot() async throws {
        let f = try fixture()
        var old = try entry(f.a, fingerprint: true)
        old.contentSHA256 = "not-a-digest"
        let persistence = SessionPersistence(backupDirectory: f.backups)
        var snapshot = SessionFile(version: 7, sourcePath: f.photos.path, scannedAt: Date(),
                                   entries: [old], fileIDEncoding: .percentEncodedFileSystemPath)
        var result = await persistence.save(snapshot, for: f.photos, sequence: 1)
        XCTAssertEqual(result, .rejectedInvalidSnapshot)
        old.contentSHA256 = nil
        snapshot.entries = [old]
        let record = SessionRecoveryEntry(entry: old)
        snapshot.recoveryEntries = [record, record]
        result = await persistence.save(snapshot, for: f.photos, sequence: 2)
        XCTAssertEqual(result, .rejectedInvalidSnapshot)
        XCTAssertFalse(FileManager.default.fileExists(atPath: f.sidecar.path))
    }
}

extension SessionStore {
    var pendingSessionRecoveryEntries: [SessionRecoveryEntry] {
        sessionRecoveryEntries.filter { $0.resolvedFileID == nil }
    }
}

private actor CheckGate {
    private var isReleased = false
    private var continuations: [CheckedContinuation<Void, Never>] = []
    func wait() async {
        if isReleased { return }
        await withCheckedContinuation { continuations.append($0) }
    }
    func release() {
        isReleased = true
        continuations.forEach { $0.resume() }
        continuations = []
    }
}

private actor ReadCounter {
    private(set) var count = 0
    func record() { count += 1 }
}
