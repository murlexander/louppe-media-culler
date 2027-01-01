import Foundation
import XCTest
@testable import Louppe

@MainActor
final class CompactSessionPersistenceTests: XCTestCase {
    func testProductionEncodingIsCompactSortedDeterministicAndPreservesEverySchemaField() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        var session = try makeSession(fixture)
        let persistence = SessionPersistence(backupDirectory: fixture.backups)
        let saved = await persistence.save(session, for: fixture.photos, sequence: 1)
        XCTAssertEqual(saved, .savedToSidecar)
        session.snapshotGeneration = 1
        let bytes = try Data(contentsOf: fixture.sidecar)
        let expected = try SessionPersistence.encodeSnapshot(session)
        XCTAssertEqual(bytes, expected)
        XCTAssertFalse(bytes.contains(0x0A), "Formatting must not add indentation or line breaks.")
        XCTAssertEqual(try SessionPersistence.encodeSnapshot(session), expected)
        let sorted = JSONEncoder()
        sorted.dateEncodingStrategy = .iso8601
        sorted.outputFormatting = [.sortedKeys]
        XCTAssertEqual(bytes, try sorted.encode(session))
        sorted.outputFormatting = [.prettyPrinted, .sortedKeys]
        XCTAssertLessThan(bytes.count, try sorted.encode(session).count)
        let reopened = await SessionPersistence(backupDirectory: fixture.backups).read(for: fixture.photos)
        XCTAssertTrue(reopened.problems.isEmpty)
        let decoded = try XCTUnwrap(reopened.session)
        XCTAssertEqual(try SessionPersistence.encodeSnapshot(decoded), expected,
                       "All identities, metadata timestamps, origin bytes, proof and recovery history must round-trip.")
        let backup = try XCTUnwrap(FileManager.default.contentsOfDirectory(
            at: fixture.backups, includingPropertiesForKeys: nil
        ).first { $0.pathExtension == "json" })
        XCTAssertEqual(try Data(contentsOf: backup), bytes)
    }

    /// Later saves copy unchanged entries from the one before. One wrong byte loses a decision.
    func testEverySaveAfterAnyEditWritesTheBytesOfAFullEncode() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        var session = try makeSession(fixture)
        let template = session.entries[0]
        func identity(root: String) -> FileOperationJournal.FileIdentity {
            let time = FileOperationJournal.FileIdentity.Timestamp(seconds: 4, nanoseconds: 5)
            return .init(volumeRootPath: root, volumeUUIDString: nil, systemNumber: 1, fileNumber: 2, logicalSize: 3,
                         modificationTime: time, statusChangeTime: time, birthTime: time)
        }
        // One name in its two Unicode spellings, equal under `==`.
        let roots = ["/Volumes/Caf\u{E9}", "/Volumes/Cafe\u{301}", "/"]
        var made = 0
        func newEntry() -> SessionEntry {
            var entry = template
            made += 1
            entry.filename = ["IMG_\(made).JPG", "Caf%C3%A9/\(made).JPG", "Cafe%CC%81/\(made).JPG", "%F0%9F%93%B7%22\(made).RAF"][made % 4]
            entry.fileIdentity = identity(root: roots[made % 3])
            return entry
        }
        session.entries = (0..<12).map { _ in newEntry() }
        let persistence = SessionPersistence(backupDirectory: fixture.backups)
        var random = EquivalenceRandom(seed: 7)
        for round in 0..<120 {
            let last = session.entries.count - 1
            for index in round == 0 ? [] : [[0], [last / 2], [last], [0, 1, last], Array(0...last), []].randomElement(using: &random)! {
                switch Int.random(in: 0..<8, using: &random) {
                case 0: session.entries[index].rating = Rating.yes.rawValue
                case 1: session.entries[index].ratedAt = Date(timeIntervalSince1970: .random(in: 0...4e9, using: &random))
                case 2: session.entries[index].stars = StarRating.allCases.randomElement(using: &random)
                case 3: session.entries[index].colorLabel = nil
                case 4: session.entries[index].contentSHA256 = nil
                case 5: session.entries[index].organizationOriginFolderPathBytes = Data("\(round)/\u{E9}".utf8)
                default: session.entries[index].fileIdentity = identity(root: roots.randomElement(using: &random)!)
                }
            }
            switch round % 10 {
            case 3: session.entries.remove(at: .random(in: 0...last, using: &random))
            case 5: session.entries.insert(newEntry(), at: .random(in: 0...last, using: &random))
            case 7: session.entries[.random(in: 0...last, using: &random)].filename = newEntry().filename
            case 8: session.entries.swapAt(0, last)
            case 9: session.recoveryEntries = round % 20 == 9 ? nil : [.init(entry: session.entries[0])]
            default: break
            }
            session.scannedAt = Date(timeIntervalSince1970: Double(round))
            let saved = await persistence.save(session, for: fixture.photos, sequence: UInt64(round + 1))
            XCTAssertEqual(saved, .savedToSidecar)
            session.snapshotGeneration = UInt64(round + 1)
            XCTAssertEqual(try Data(contentsOf: fixture.sidecar), try SessionPersistence.encodeSnapshot(session), "Round \(round)")
        }
        // Entries that did change still go through every check.
        for spoil in [{ $0.entries[3].rating = "maybe" }, { $0.entries[3].fileIdentity = nil },
                      { $0.entries[3].filename = $0.entries[4].filename }] as [(inout SessionFile) -> Void] {
            var spoiled = session
            spoil(&spoiled)
            let result = await persistence.save(spoiled, for: fixture.photos, sequence: 1_000)
            XCTAssertEqual(result, .rejectedInvalidSnapshot)
        }
    }

    func testOpeningSavesNothingOnlyWhenBothCopiesHoldTheSession() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        var session = try makeSession(fixture)
        session.recoveryEntries = nil
        let first = SessionPersistence(backupDirectory: fixture.backups)
        for sequence in [1, 2] as [UInt64] {
            let saved = await first.save(session, for: fixture.photos, sequence: sequence)
            XCTAssertEqual(saved, .savedToSidecar)
        }
        let backup = try XCTUnwrap(FileManager.default.contentsOfDirectory(
            at: fixture.backups, includingPropertiesForKeys: nil).first { $0.pathExtension == "json" })
        let current = try Data(contentsOf: fixture.sidecar)
        var older = session
        older.snapshotGeneration = 1
        let olderBytes = try SessionPersistence.encodeSnapshot(older)

        func openAndSave(_ edit: (inout SessionFile) -> Void = { _ in }) async throws -> UInt64? {
            let persistence = SessionPersistence(backupDirectory: fixture.backups)
            let read = await persistence.read(for: fixture.photos)
            var opened = try XCTUnwrap(read.session)
            opened.scannedAt = Date()
            opened.snapshotGeneration = nil
            edit(&opened)
            let saved = await persistence.save(opened, for: fixture.photos, sequence: 1, access: try XCTUnwrap(read.access))
            XCTAssertEqual(saved, .savedToSidecar)
            let bytes = try Data(contentsOf: fixture.sidecar)
            XCTAssertEqual(try Data(contentsOf: backup), bytes)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode(SessionFile.self, from: bytes).snapshotGeneration
        }
        func restore() throws {
            try current.write(to: fixture.sidecar)
            try current.write(to: backup)
        }

        var generation = try await openAndSave()
        XCTAssertEqual(generation, 2, "Nothing changed, so nothing is written.")
        generation = try await openAndSave { $0.entries[1].rating = Rating.yes.rawValue }
        XCTAssertEqual(generation, 3, "A changed entry")
        try restore()
        try FileManager.default.removeItem(at: backup)
        generation = try await openAndSave()
        XCTAssertEqual(generation, 3, "A missing backup")
        for (name, bytes) in [("An older backup", olderBytes), ("A damaged backup", current.dropLast())] {
            try restore()
            try bytes.write(to: backup)
            generation = try await openAndSave()
            XCTAssertEqual(generation, 3, name)
        }
    }

    func testCompactEncoderPreservesLegacyPairAndAbsentSchemaMarkers() throws {
        let session = SessionFile(
            version: 1, sourcePath: "/private/tmp/LouppeLegacy", scannedAt: Date(timeIntervalSince1970: 10),
            entries: [.init(filename: "A.RAF", pairedFilename: "A.JPG", rating: Rating.yes.rawValue,
                            ratedAt: Date(timeIntervalSince1970: 20))]
        )
        let bytes = try SessionPersistence.encodeSnapshot(session)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(SessionFile.self, from: bytes)
        XCTAssertEqual(decoded.entries.first?.pairedFilename, "A.JPG")
        XCTAssertNil(decoded.fileIDEncoding)
        XCTAssertNil(decoded.snapshotGeneration)
        XCTAssertNil(decoded.recoveryEntries)
        XCTAssertEqual(try SessionPersistence.encodeSnapshot(decoded), bytes)
    }

    func testCompactSnapshotByteCeilingStillFailsBeforeWritingAndAllowsBoundarySize() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let session = try makeSession(fixture)
        var expected = session
        expected.snapshotGeneration = 1
        let bytes = try SessionPersistence.encodeSnapshot(expected)
        let tooSmall = SessionPersistence(backupDirectory: fixture.backups,
                                          maximumSnapshotBytesForTesting: bytes.count - 1)
        let rejected = await tooSmall.save(session, for: fixture.photos, sequence: 1)
        XCTAssertEqual(rejected, .failed(.init(sidecar: .snapshotTooLarge, backup: .snapshotTooLarge)))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.sidecar.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.backups.path))
        let boundary = SessionPersistence(backupDirectory: fixture.backups,
                                          maximumSnapshotBytesForTesting: bytes.count)
        let saved = await boundary.save(session, for: fixture.photos, sequence: 1)
        XCTAssertEqual(saved, .savedToSidecar)
        XCTAssertEqual(try Data(contentsOf: fixture.sidecar), bytes)
    }

    func testCompactSaveRetainsExactByteCASAgainstWhitespaceOnlyExternalEdits() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let session = try makeSession(fixture)
        let persistence = SessionPersistence(backupDirectory: fixture.backups)
        let saved = await persistence.save(session, for: fixture.photos, sequence: 1)
        XCTAssertEqual(saved, .savedToSidecar)
        let read = await persistence.read(for: fixture.photos)
        let access = try XCTUnwrap(read.access)
        let decoded = try XCTUnwrap(read.session)
        let pretty = JSONEncoder()
        pretty.dateEncodingStrategy = .iso8601
        pretty.outputFormatting = [.prettyPrinted, .sortedKeys]
        let externallyChanged = try pretty.encode(decoded)
        try externallyChanged.write(to: fixture.sidecar, options: .atomic)
        let backup = try XCTUnwrap(FileManager.default.contentsOfDirectory(
            at: fixture.backups, includingPropertiesForKeys: nil
        ).first { $0.pathExtension == "json" })
        let backupBefore = try Data(contentsOf: backup)
        let conflict = await persistence.save(decoded, for: fixture.photos, sequence: 2, access: access)
        XCTAssertEqual(conflict, .sidecarChanged)
        XCTAssertEqual(try Data(contentsOf: fixture.sidecar), externallyChanged)
        XCTAssertEqual(try Data(contentsOf: backup), backupBefore)
    }

    private struct Fixture {
        let root: URL
        let photos: URL
        let backups: URL
        let original: URL
        var sidecar: URL { photos.appendingPathComponent(SessionConstants.sidecarName) }
    }

    private func makeFixture() throws -> Fixture {
        let root = URL(fileURLWithPath: "/private/tmp/LouppeCompactPersistence-\(UUID())")
        let photos = root.appendingPathComponent("Photos")
        try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
        let original = photos.appendingPathComponent("A.JPG")
        try Data([0, 1, 2, 3]).write(to: original)
        return Fixture(root: root, photos: photos, backups: root.appendingPathComponent("Backups"),
                       original: original)
    }

    private func makeSession(_ fixture: Fixture) throws -> SessionFile {
        let entry = SessionEntry(
            filename: "A.JPG", pairedFilename: nil, rating: Rating.no.rawValue,
            ratedAt: Date(timeIntervalSince1970: 100), stars: .four,
            starsChangedAt: Date(timeIntervalSince1970: 101), colorLabel: .purple,
            colorChangedAt: Date(timeIntervalSince1970: 102),
            fileIdentity: try FileOperationJournal.captureIdentity(at: fixture.original),
            contentSHA256: String(repeating: "ab", count: 32),
            organizationOriginFolderPathBytes: Data("Original/\u{00E9}".utf8)
        )
        var empty = entry
        empty.filename = "Unrated.JPG"
        empty.rating = Rating.undecided.rawValue
        empty.ratedAt = nil
        empty.stars = nil
        empty.starsChangedAt = nil
        empty.colorLabel = nil
        empty.colorChangedAt = nil
        empty.contentSHA256 = nil
        empty.organizationOriginFolderPathBytes = Data()
        return SessionFile(
            version: SessionConstants.currentSchemaVersion, sourcePath: fixture.photos.path,
            scannedAt: Date(timeIntervalSince1970: 200), entries: [entry, empty],
            fileIDEncoding: .percentEncodedFileSystemPath,
            recoveryEntries: [
                .init(id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!, entry: entry),
                .init(id: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!, entry: entry,
                      resolvedFileID: "Restored.JPG"),
            ]
        )
    }
}
