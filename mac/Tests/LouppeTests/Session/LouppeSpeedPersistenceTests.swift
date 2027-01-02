import Foundation
import XCTest
@testable import Louppe

/// Opt-in measurements: fixtures and correctness checks remain outside timing.
/// These are in-memory CPU experiments, not removable-volume acceptance tests.
@MainActor
final class LouppeSpeedPersistenceTests: XCTestCase {
    func testSnapshotCaptureAndDetachedConstruction() async throws {
        try SpeedBenchmark.requireEnabled()
        let report = SpeedReport(suite: "persistence-snapshot")
        for count in SpeedBenchmark.sizes {
            let items = (0..<count).map { makeItem($0) }
            let retained = [
                SessionEntry(filename: items[0].id, pairedFilename: nil,
                             rating: Rating.no.rawValue, ratedAt: nil),
                SessionEntry(filename: "MISSING.JPG", pairedFilename: nil,
                             rating: Rating.no.rawValue, ratedAt: nil)
            ]
            var latest = capture(items, retained: retained)
            try report.measure(name: "snapshot.main-capture.unpaired", count: count) {
                latest = capture(items, retained: retained)
            }
            XCTAssertEqual(latest.files.count, count)
            let frozen = latest
            items[0].primaryFile.setRating(.no, ratedAt: Date(timeIntervalSince1970: 999))
            var built = frozen.makeSession()
            try await report.measureAsync(name: "snapshot.detached-entry-build.unpaired", count: count) {
                built = await Task.detached(priority: .utility) { frozen.makeSession() }.value
            }
            XCTAssertEqual(built.entries.count, count + 1)
            XCTAssertEqual(built.entries[0].rating, Rating.yes.rawValue,
                           "Detached construction must consume frozen metadata.")
            XCTAssertEqual(built.entries[0].fileIdentity, items[0].primaryFile.scannedIdentity)
            XCTAssertEqual(built.entries[0].organizationOriginFolderPathBytes, Data("Original".utf8))
            XCTAssertEqual(built.entries.filter { $0.filename == items[0].id }.count, 1)
            XCTAssertEqual(built.entries.last?.filename, "MISSING.JPG")
        }
        try report.finish()
    }

    func testSnapshotEncoding() throws {
        try SpeedBenchmark.requireEnabled()
        let report = SpeedReport(suite: "persistence-json-format")
        for count in SpeedBenchmark.sizes {
            let entries = (0..<count).map { index in
                SessionEntry(
                    filename: "Album/FRAME_\(index).JPG", pairedFilename: nil,
                    rating: index.isMultiple(of: 2) ? Rating.yes.rawValue : Rating.no.rawValue,
                    ratedAt: Date(timeIntervalSince1970: 1_000 + Double(index)),
                    stars: .four, starsChangedAt: Date(timeIntervalSince1970: 1_001),
                    colorLabel: .purple, colorChangedAt: Date(timeIntervalSince1970: 1_002),
                    fileIdentity: identity(index),
                    contentSHA256: String(repeating: "ab", count: 32),
                    organizationOriginFolderPathBytes: Data("Original".utf8)
                )
            }
            let session = SessionFile(
                version: SessionConstants.currentSchemaVersion, sourcePath: "/private/tmp/LouppeSpeed",
                scannedAt: Date(timeIntervalSince1970: 2_000), entries: entries,
                fileIDEncoding: .percentEncodedFileSystemPath, snapshotGeneration: 8,
                recoveryEntries: [SessionRecoveryEntry(entry: entries[0])]
            )
            let canonicalEncoder = makeEncoder(format: [.sortedKeys])
            let canonical = try canonicalEncoder.encode(session)
            var production = Data()
            try report.measure(name: "json.encode.production-compact-sorted", count: count) {
                production = try SessionPersistence.encodeSnapshot(session)
            }
            XCTAssertEqual(production, canonical)
        }
        try report.finish()
    }

    func testCompletedGroupConstructionDistributions() throws {
        try SpeedBenchmark.requireEnabled()
        let report = SpeedReport(suite: "group-construction")
        for count in SpeedBenchmark.sizes {
            let ids = (0..<count).map { String(format: "%08d", $0) }
            let exactSets = stride(from: 0, to: count - 1, by: 2).map { [ids[$0], ids[$0 + 1]] }
            let exact = DuplicateBurstAnalysis.Result(
                exactDuplicateItemSets: exactSets, visualFingerprints: [], burstCandidates: [],
                analyzedExactFileCount: count, analyzedVisualPhotoCount: 0
            )
            var groups: [DuplicateBurstAnalysis.Group] = []
            try report.measure(name: "groups.exact.pairs", count: count) {
                groups = exact.groups(for: .exactDuplicates, visualDistance: 8, burstInterval: 2)
            }
            XCTAssertEqual(groups.map(\.itemIDs), exactSets)
            try report.measure(name: "groups.exact.pairs.production-cancellable", count: count) {
                groups = try exact.groupsCancellable(for: .exactDuplicates, visualDistance: 8, burstInterval: 2)
            }
            XCTAssertEqual(groups.map(\.itemIDs), exactSets)
            for distribution in ["equal", "paired-random", "random"] {
                let fingerprints = ids.enumerated().map { index, id in
                    DuplicateBurstAnalysis.VisualFingerprint(
                        itemID: id,
                        hash: distribution == "equal" ? 0 : mixedHash(UInt64(distribution == "paired-random" ? index / 2 : index))
                    )
                }
                let visual = DuplicateBurstAnalysis.Result(
                    exactDuplicateItemSets: [], visualFingerprints: fingerprints, burstCandidates: [],
                    analyzedExactFileCount: 0, analyzedVisualPhotoCount: count
                )
                try report.measure(name: "groups.similar.\(distribution)", count: count) {
                    groups = visual.groups(for: .likelySimilarPhotos, visualDistance: 8, burstInterval: 2)
                }
                let referenceGroups = groups
                try report.measure(name: "groups.similar.\(distribution).production-cancellable", count: count) {
                    groups = try visual.groupsCancellable(for: .likelySimilarPhotos, visualDistance: 8, burstInterval: 2)
                }
                XCTAssertEqual(groups, referenceGroups)
                let groupedIDs = groups.flatMap(\.itemIDs)
                XCTAssertEqual(Set(groupedIDs).count, groupedIDs.count,
                               "A displayed item must never appear in two groups.")
                XCTAssertTrue(Set(groupedIDs).isSubset(of: Set(ids)))
                XCTAssertTrue(groups.allSatisfy { $0.itemIDs.count >= 2 })
                if distribution == "equal" {
                    XCTAssertEqual(groups.count, 1)
                    XCTAssertEqual(groups[0].itemIDs, ids)
                } else if distribution == "paired-random" {
                    XCTAssertEqual(Set(groupedIDs), Set(ids.prefix(count - count % 2)),
                                   "Exact hash families must survive the bounded near-match search.")
                }
            }
        }
        try report.finish()
    }

    /// Capture bursts read dates only, so production builds no exact or visual inputs.
    func testBurstInputConstruction() throws {
        try SpeedBenchmark.requireEnabled()
        let report = SpeedReport(suite: "burst-input-allocation")
        for count in SpeedBenchmark.sizes {
            let items = (0..<count).map { makeItem($0) }
            var production: [DuplicateBurstAnalysis.Input] = []
            try report.measure(name: "burst.input.metadata-only-production", count: count) {
                production = DuplicateBurstAnalysis.inputs(from: items, mode: .captureBursts)
            }
            XCTAssertTrue(production.allSatisfy { $0.exactFiles.isEmpty && $0.visualFiles.isEmpty })
            let productionResult = try DuplicateBurstAnalysis.analyze(production, mode: .captureBursts)
            XCTAssertEqual(productionResult.analyzedExactFileCount, 0)
            XCTAssertEqual(productionResult.analyzedVisualPhotoCount, 0)
            XCTAssertFalse(productionResult.supports(.likelySimilarPhotos))
        }
        try report.finish()
    }

    /// Undo of Select All → decision hands each restored decision to the
    /// counts; mapping and reading every file again took 2.8 times as long.
    func testUndoOfABatchDecisionStaysNearTheDecision() throws {
        try SpeedBenchmark.requireEnabled()
        let report = SpeedReport(suite: "persistence-batch-undo")
        let count = 100_000
        let store = heldStore()
        let root = URL(fileURLWithPath: "/private/tmp/LouppeSpeed")
        store.items = (0..<count).map { index in
            let day = 1 + index % 28
            return pair(index, rawFolder: "2026-10-\(day)", jpegFolder: index % 10 == 0 ? "2026-11-\(day)" : "2026-10-\(day)")
        }
        store.sort.ascending = false // Builds the visible list.
        store.phase = .ready
        store.pauseQualityCueAnalysis()
        store.toggleSessionContentChecks() // Paused: the decision alone.
        store.replaceArchiveFolderIndex(ArchiveFolderIndex(root: root, directories: [], items: store.items))
        XCTAssertNotNil(store.archiveFolderProgress)

        try report.measure(name: "batch.decision", count: count,
                           prepare: { if store.canUndo { store.undo() }; store.selectAllVisible() }) { store.rate(.yes) }
        XCTAssertTrue(store.items.allSatisfy { $0.rating == .yes })
        let decision = try XCTUnwrap(report.rows.last).medianMS
        store.undo()
        try report.measure(name: "batch.undo", count: count,
                           prepare: { store.selectAllVisible(); store.rate(.no) }) { store.undo() }
        XCTAssertEqual(store.ratedCount, 0)
        XCTAssertTrue(store.items.allSatisfy { $0.ratingState == .undecided })
        XCTAssertLessThan(try XCTUnwrap(report.rows.last).medianMS / decision, 2)
        try report.finish()
    }

    /// Resume must reach its first file in about the time of sorting the same
    /// IDs; sorting whole files with hashed lookups took 23 times as long.
    func testContentCheckPreparationStaysNearAPlainSort() async throws {
        try SpeedBenchmark.requireEnabled()
        let report = SpeedReport(suite: "persistence-proof-queue")
        let count = 100_000
        let (started, signal) = AsyncStream.makeStream(of: Void.self)
        let store = heldStore { signal.yield() }
        store.items = (0..<count).map { pair(($0 * 7_919) % count, rawFolder: "Day \($0 % 28)", jpegFolder: "Day \($0 % 28)") }
        store.sort.ascending = false // Builds the visible list.
        store.phase = .ready
        store.pauseQualityCueAnalysis()
        store.toggleSessionContentChecks()
        store.selectAllVisible()
        store.rate(.yes)
        var samples: [Double] = []
        for _ in 0...SpeedBenchmark.repetitions {
            let start = ContinuousClock.now
            store.toggleSessionContentChecks()
            guard store.sessionContentCheck == .checking(done: 0, total: 2 * count) else {
                return XCTFail("Resume must queue every file, not \(store.sessionContentCheck)")
            }
            for await _ in started { break }
            samples.append(SpeedBenchmark.milliseconds(start))
            store.toggleSessionContentChecks()
            XCTAssertEqual(store.sessionContentCheck, .paused)
        }
        try report.recordSamples(name: "proof.resume-to-first-file", count: 2 * count, samplesMS: Array(samples.dropFirst()))
        let resume = try XCTUnwrap(report.rows.last).medianMS
        let ids = Array(Set(store.items.flatMap { $0.individualFiles.map(\.id) }))
        var sorted: [String] = []
        try report.measure(name: "proof.plain-id-sort", count: 2 * count) { sorted = ids.sorted() }
        XCTAssertEqual(sorted.count, 2 * count)
        XCTAssertLessThan(resume / (try XCTUnwrap(report.rows.last).medianMS), 8)
        try report.finish()
    }

    /// A store whose content checks start and then never finish.
    private func heldStore(onStart: @escaping @Sendable () -> Void = {}) -> SessionStore {
        SessionStore(sessionContentVerification: { _, _ in
            onStart()
            try await Task.sleep(for: .seconds(3_600))
            throw CancellationError()
        })
    }

    private func pair(_ index: Int, rawFolder: String, jpegFolder: String) -> PhotoItem {
        func file(_ id: String, _ number: Int) -> PhotoFile {
            PhotoFile(id: id, url: URL(fileURLWithPath: "/private/tmp/LouppeSpeed/\(id)"), captureDate: nil,
                      cameraModel: nil, lensModel: nil, fileSize: 1, scannedIdentity: identity(number))
        }
        let stem = String(format: "DSCF%06d", index)
        return PhotoItem(primaryFile: file("\(rawFolder)/\(stem).RAF", 2 * index),
                         pairedFile: file("\(jpegFolder)/\(stem).JPG", 2 * index + 1))
    }

    private func capture(_ items: [PhotoItem], retained: [SessionEntry]) -> SessionSnapshotCapture {
        SessionSnapshotCapture(sourcePath: "/private/tmp/LouppeSpeed", items: items,
                               retainedEntries: retained,
                               originPaths: [items[0].id: Data("Original".utf8)])
    }

    private func makeEncoder(format: JSONEncoder.OutputFormatting) -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = format
        return encoder
    }

    private func makeItem(_ index: Int) -> PhotoItem {
        let id = "FRAME_\(index).JPG"
        let file = PhotoFile(
            id: id, url: URL(fileURLWithPath: "/private/tmp/LouppeSpeed/\(id)"),
            captureDate: Date(timeIntervalSince1970: 1_000 + Double(index / 2) * 4 + Double(index % 2) * 0.25),
            cameraModel: "Synthetic Camera", lensModel: "Synthetic Lens", fileSize: 4_000_000,
            scannedIdentity: identity(index), rating: .yes, ratedAt: Date(timeIntervalSince1970: 123),
            starRating: .four, colorLabel: .purple
        )
        return PhotoItem(primaryFile: file)
    }

    private func identity(_ index: Int) -> FileOperationJournal.FileIdentity {
        .init(volumeRootPath: "/", volumeUUIDString: "11111111-2222-3333-4444-555555555555",
              systemNumber: 1, fileNumber: UInt64(index + 1), logicalSize: 4_000_000,
              modificationTime: .init(seconds: 1_000, nanoseconds: 123),
              statusChangeTime: .init(seconds: 1_001, nanoseconds: 456),
              birthTime: .init(seconds: 999, nanoseconds: 789))
    }

    private func mixedHash(_ input: UInt64) -> UInt64 {
        var value = input &+ 0x9E37_79B9_7F4A_7C15
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}
