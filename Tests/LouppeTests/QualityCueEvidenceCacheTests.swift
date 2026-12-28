import Combine
import ImageIO
import XCTest
@testable import Louppe

/// Persisted clipping evidence: counters decide, never wall-clock time. A
/// reopen measures nothing, a changed file is measured once, the folder walk
/// estimates from thumbnails, and only a shown photo is measured exactly.
@MainActor
final class QualityCueEvidenceCacheTests: XCTestCase {
    // MARK: - Reopen

    func testRealOpeningOfNestedFoldersRestoresEvidenceAndLeavesTheSourceAlone() async throws {
        let root = try temporaryDirectory()
        let media = root.appendingPathComponent("media", isDirectory: true)
        let names = ["root.jpg", "A/one.jpg", "A/Nested/two.jpg", "B/three.jpg"]
        for name in names {
            let url = media.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try writeImage(to: url, highlightFraction: 0.25, size: 48)
        }
        let cache = root.appendingPathComponent("cue-cache", isDirectory: true)
        func openedStore(_ measurements: CueMeasurements) async throws -> SessionStore {
            let name = "QualityCueEvidenceCacheTests.\(UUID().uuidString)"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
            CameraQualityWarningPreferences().save(to: defaults)
            addTeardownBlock { defaults.removePersistentDomain(forName: name) }
            let store = SessionStore(
                persistence: SessionPersistence(backupDirectory: root.appendingPathComponent("backups")),
                reviewDefaults: defaults,
                archiveNavigationPersistence: ArchiveNavigationPersistence(fileURL: root.appendingPathComponent("navigation.json")),
                qualityCueMeasurement: { await measurements.exact($0) },
                qualityCueResources: { .init(lowPower: false, thermal: .nominal) },
                qualityCueRest: { _ in await measurements.rest() })
            store.qualityCueApproximateMeasurement = { await measurements.approximate($0) }
            store.qualityCueEvidenceCacheDirectory = cache
            store.qualityCueEvidenceFlushDelay = .milliseconds(1)
            store.openFolder(media)
            try await waitUntil {
                if case .ready = store.phase { return true }
                return false
            }
            try await settle(store, evidence: 4)
            return store
        }
        func closed(_ store: SessionStore) async {
            store.beginTerminationPreparation()
            _ = await store.saveSessionForTermination()
            await store.flushQualityCueEvidenceForTesting()
        }

        let first = CueMeasurements()
        let opened = try await openedStore(first)
        let firstCalls = await first.snapshot
        XCTAssertEqual(firstCalls.exact.count, 1, "The shown photo")
        XCTAssertEqual(firstCalls.approximate.count, 3)
        let states = cueStates(opened)
        XCTAssertEqual(opened.qualityCueEvidenceCacheForTesting?.storedRecordsForTesting()?.map(\.path),
                       ["A/Nested/two.jpg", "A/one.jpg", "B/three.jpg", "root.jpg"])
        await closed(opened)

        let second = CueMeasurements()
        let reopened = try await openedStore(second)
        let secondCalls = await second.snapshot
        XCTAssertEqual(secondCalls.approximate + secondCalls.exact, [])
        XCTAssertEqual(cueStates(reopened), states)
        XCTAssertEqual(reopened.qualityCueEvidenceCacheForTesting?.snapshotWritesForTesting, 0)
        await closed(reopened)

        XCTAssertEqual(try snapshotFiles(in: cache).count, 1)
        let sourceFiles = try XCTUnwrap(FileManager.default.enumerator(at: media, includingPropertiesForKeys: nil))
            .compactMap { ($0 as? URL)?.lastPathComponent }
        XCTAssertFalse(sourceFiles.contains { $0.hasSuffix(".lqc") }, "Evidence never lands beside originals")
        XCTAssertEqual(Set(sourceFiles.filter { $0.hasSuffix(".jpg") }).count, 4)
    }

    // MARK: - Exact on show

    // MARK: - Publication and pacing

    // MARK: - Real pipelines

    // MARK: - JPEG XL thumbnails built by the walk

    // MARK: - Snapshot rules

    func testExactAlwaysWinsAndIdentityOwnsHits() throws {
        let folder = try temporaryDirectory()
        let directory = try temporaryDirectory()
        let items = syntheticItems(count: 3, in: folder)
        let cache = try XCTUnwrap(QualityCueEvidenceCache(folder: folder, cacheDirectory: directory))
        cache.record(evidence(items[0], highlights: 30, approximate: true), for: items[0])
        cache.record(evidence(items[0], highlights: 12), for: items[0])
        cache.record(evidence(items[0], highlights: 40, approximate: true), for: items[0])
        cache.record(evidence(items[1], highlights: 5, approximate: true), for: items[1])
        cache.record(evidence(items[1], highlights: 7, approximate: true), for: items[1])
        // Failed and fallback measurements are retried, never stored.
        cache.record(QualityCueEvidence(item: items[2], analysis: nil, source: .renderedPreview), for: items[2])
        cache.record(QualityCueEvidence(item: items[2], analysis: analysis(highlights: 1), source: .renderedPreview,
                                        rawFallback: true), for: items[2])
        XCTAssertTrue(cache.flush())
        XCTAssertFalse(cache.flush(), "Nothing new: no second write")

        let reopened = try XCTUnwrap(QualityCueEvidenceCache(folder: folder, cacheDirectory: directory))
        let hits = Dictionary(uniqueKeysWithValues: reopened.evidence(for: items))
        XCTAssertEqual(hits.count, 2)
        XCTAssertEqual(hits[items[0].id]?.highlightCount, 12)
        XCTAssertEqual(hits[items[0].id]?.isApproximate, false)
        XCTAssertEqual(hits[items[1].id]?.highlightCount, 7)
        XCTAssertEqual(hits[items[1].id]?.isApproximate, true)
        XCTAssertEqual(hits[items[0].id], evidence(items[0], highlights: 12))

        // Same path, another file: every identity field must match.
        let replaced = syntheticItems(count: 3, in: folder, inodeOffset: 100)
        XCTAssertTrue(reopened.evidence(for: replaced).isEmpty)
        let resized = syntheticItems(count: 3, in: folder, fileSize: 2)
        XCTAssertTrue(reopened.evidence(for: resized).isEmpty)
        let touched = syntheticItems(count: 3, in: folder, modifiedSeconds: 2)
        XCTAssertTrue(reopened.evidence(for: touched).isEmpty)
        // A new file's estimate replaces the old file's exact entry.
        reopened.record(evidence(replaced[0], highlights: 3, approximate: true), for: replaced[0])
        XCTAssertTrue(reopened.flush())
        let again = try XCTUnwrap(QualityCueEvidenceCache(folder: folder, cacheDirectory: directory))
        XCTAssertEqual(again.evidence(for: replaced).map(\.1.highlightCount), [3])
        XCTAssertTrue(again.evidence(for: items).isEmpty, "Unmatched entries are not written again")
    }

    func testContextsAndFolderOwnTheSnapshot() throws {
        let folder = try temporaryDirectory()
        let directory = try temporaryDirectory()
        let items = syntheticItems(count: 2, in: folder, pathExtensions: ["RAF", "JPG"])
        func cache(analyzer: String = "A1", decoder: String = "27.2.0|26B1") -> QualityCueEvidenceCache? {
            QualityCueEvidenceCache(folder: folder, cacheDirectory: directory,
                                    analyzerContext: analyzer, decoderContext: decoder)
        }
        let written = try XCTUnwrap(cache())
        written.record(QualityCueEvidence(item: items[0], analysis: analysis(highlights: 9), source: .rawDecode),
                       for: items[0])
        written.record(evidence(items[1], highlights: 4), for: items[1])
        // An estimate is never a RAW decode, and exact RAW evidence is.
        written.record(QualityCueEvidence(item: items[1], analysis: analysis(highlights: 4), source: .rawDecode),
                       for: items[1])
        XCTAssertTrue(written.flush())
        XCTAssertEqual(try XCTUnwrap(cache()).evidence(for: items).count, 2)
        XCTAssertEqual(try XCTUnwrap(cache(decoder: "27.3.0|26C1")).evidence(for: items).map(\.0), [items[1].id],
                       "Another OS build keeps rendered evidence and drops RAW decodes")
        XCTAssertTrue(try XCTUnwrap(cache(analyzer: "A2")).evidence(for: items).isEmpty)
        let elsewhere = try temporaryDirectory()
        XCTAssertTrue(try XCTUnwrap(QualityCueEvidenceCache(folder: elsewhere, cacheDirectory: directory,
            analyzerContext: "A1", decoderContext: "27.2.0|26B1")).evidence(for: items).isEmpty)
        XCTAssertFalse(QualityCueEvidenceCache.analyzerContext.contains(String(
            CameraQualityWarningPreferences.defaultClippingPercentageThreshold)),
            "The user's thresholds are not part of the key")
    }

    func testEveryTruncationAndForeignDataDecodeToNothing() throws {
        let folder = try temporaryDirectory()
        let items = syntheticItems(count: 12, in: folder)
        let cache = try XCTUnwrap(QualityCueEvidenceCache(folder: folder, cacheDirectory: try temporaryDirectory()))
        for item in items { cache.record(evidence(item, highlights: 3, approximate: true), for: item) }
        XCTAssertTrue(cache.flush())
        let data = try Data(contentsOf: cache.cacheURL)
        XCTAssertEqual(cache.storedRecordsForTesting()?.count, 12)
        let binding = "binding"
        let entries: [String: QualityCueEvidenceCache.Record] = ["a.jpg": .init(identityHigh: 1, identityLow: 2,
            source: .renderedPreview, isApproximate: true, width: 320, height: 213, sampleCount: 68_160,
            shadowCount: 10, highlightCount: 20)]
        let encoded = try XCTUnwrap(QualityCueEvidenceCache.encode(entries, analyzerContext: "A", decoderContext: "D",
                                                                   folderBinding: binding))
        XCTAssertEqual(QualityCueEvidenceCache.decode(encoded, analyzerContext: "A", decoderContext: "D",
                                                      folderBinding: binding), entries)
        for length in 0..<encoded.count {
            XCTAssertNil(QualityCueEvidenceCache.decode(encoded.prefix(length), analyzerContext: "A",
                decoderContext: "D", folderBinding: binding), "prefix \(length)")
        }
        for index in encoded.indices {
            var damaged = encoded
            damaged[index] ^= 1
            XCTAssertNil(QualityCueEvidenceCache.decode(damaged, analyzerContext: "A", decoderContext: "D",
                                                        folderBinding: binding), "byte \(index)")
        }
        XCTAssertNil(QualityCueEvidenceCache.decode(encoded + Data([0]), analyzerContext: "A",
                                                    decoderContext: "D", folderBinding: binding))
        XCTAssertGreaterThan(data.count, encoded.count)
    }

    func testOldestSnapshotsAreEvictedAndForeignFilesStay() throws {
        let folder = try temporaryDirectory()
        let directory = try temporaryDirectory()
        let old = Date(timeIntervalSinceNow: -30 * 24 * 60 * 60)
        var stale: [URL] = []
        for index in 0..<(QualityCueEvidenceCache.maximumFolderSnapshots + 4) {
            let url = directory.appendingPathComponent(
                String(repeating: "0", count: 60) + String(format: "%04x", index) + ".lqc")
            try Data([1]).write(to: url)
            try FileManager.default.setAttributes([.modificationDate: old.addingTimeInterval(Double(index))],
                                                  ofItemAtPath: url.path)
            stale.append(url)
        }
        let foreign = directory.appendingPathComponent("notes.txt")
        try Data("keep".utf8).write(to: foreign)
        try FileManager.default.setAttributes([.modificationDate: old.addingTimeInterval(-100)], ofItemAtPath: foreign.path)
        let cache = try XCTUnwrap(QualityCueEvidenceCache(folder: folder, cacheDirectory: directory))
        let item = syntheticItems(count: 1, in: folder)[0]
        cache.record(evidence(item, highlights: 1), for: item)
        XCTAssertTrue(cache.flush())
        XCTAssertEqual(try snapshotFiles(in: directory).count, QualityCueEvidenceCache.maximumFolderSnapshots)
        XCTAssertTrue(FileManager.default.fileExists(atPath: cache.cacheURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: foreign.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: stale[0].path), "Oldest first")
        XCTAssertFalse(FileManager.default.fileExists(atPath: stale[4].path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: stale[5].path))
    }

    // MARK: - Fixtures

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("LouppeCueEvidence-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func writeImage(to url: URL, highlightFraction: Double, size: Int) throws {
        let height = size * 3 / 4
        let context = try XCTUnwrap(CGContext(data: nil, width: size, height: height, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(gray: 0.5, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: size, height: height))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: Double(size) * highlightFraction, height: Double(height)))
        let image = try XCTUnwrap(context.makeImage())
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.95] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        try (data as Data).write(to: url, options: .atomic)
    }

    private func scan(_ folder: URL) throws -> [PhotoItem] {
        try FolderScanner.scan(folder, progress: { _ in }).sorted { $0.displayName < $1.displayName }
    }

    private func snapshotFiles(in directory: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == QualityCueEvidenceCache.snapshotExtension }
    }

    private func syntheticItems(count: Int, in folder: URL, inodeOffset: UInt64 = 0, fileSize: Int64 = 1,
                                modifiedSeconds: Int64 = 1, pathExtensions: [String]? = nil) -> [PhotoItem] {
        (0..<count).map { index in
            let id = String(format: "sub/SYNTHETIC_%05d.", index) + (pathExtensions?[index] ?? "JPG")
            let time = FileOperationJournal.FileIdentity.Timestamp(seconds: modifiedSeconds, nanoseconds: 7)
            return PhotoItem(primaryFile: PhotoFile(
                id: id, url: folder.appendingPathComponent(id),
                captureDate: Date(timeIntervalSince1970: Double(index)), cameraModel: nil, lensModel: nil,
                fileSize: fileSize,
                scannedIdentity: FileOperationJournal.FileIdentity(volumeRootPath: "/Volumes/CUES",
                    volumeUUIDString: "0A0A0A0A-0000-4000-8000-000000000001", systemNumber: 77,
                    fileNumber: UInt64(index) + 1_000 + inodeOffset, logicalSize: fileSize, modificationTime: time,
                    statusChangeTime: time, birthTime: time)))
        }
    }

    private func analysis(highlights: Int) -> HistogramAnalysis {
        HistogramAnalysis(bins: [], sampleCount: 100, shadowCount: 0, highlightCount: highlights, width: 10, height: 10)
    }

    private func evidence(_ item: PhotoItem, highlights: Int, approximate: Bool = false) -> QualityCueEvidence {
        QualityCueEvidence(item: item, analysis: analysis(highlights: highlights), source: .renderedPreview,
                           isApproximate: approximate)
    }

    /// The walk has finished, the expected evidence is in, the snapshot is written.
    private func settle(_ store: SessionStore, evidence count: Int) async throws {
        try await waitUntil { store.isQualityCueWalkIdleForTesting && store.qualityCueEvidence.count == count }
        await store.flushQualityCueEvidenceForTesting()
    }

    private func cueStates(_ store: SessionStore) -> [String] {
        store.items.map { item in
            let evidence = store.qualityEvidence(for: item)
            let cues = store.qualityCues(for: item).map { "\($0.kind):\($0.measuredValue)" }.joined(separator: ",")
            return "\(item.displayName) \(store.qualityCueStatus(for: item)) \(evidence?.isApproximate ?? false) "
                + "\(evidence?.sampleCount ?? -1)/\(evidence?.shadowCount ?? -1)/\(evidence?.highlightCount ?? -1) "
                + "\(evidence?.width ?? -1)x\(evidence?.height ?? -1) [\(cues)]"
        }
    }

    private func waitUntil(timeout: Duration = .seconds(10), _ condition: () async -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while !(await condition()), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(2))
        }
        let satisfied = await condition()
        XCTAssertTrue(satisfied, "The cue walk did not reach the expected state")
        if !satisfied { throw CueEvidenceTimeout() }
    }
}

private struct CueEvidenceTimeout: Error {}

/// Records every measurement by kind. Estimates and exact results differ, so
/// a test can tell which one a photo holds.
private actor CueMeasurements {
    static let exactHighlights = 12
    struct Snapshot: Sendable {
        let approximate: [String]
        let exact: [String]
    }
    private var approximate: [String] = []
    private var exact: [String] = []
    /// Measurements started before each rest: the batch boundaries.
    private(set) var restBoundaries: [Int] = []
    private let highlightPercent: Int
    private let exactFails: Bool
    private var heldExact: Set<String> = []
    /// Held exact measurements that ended by cancellation.
    private(set) var retiredExact: [String] = []

    init(highlightPercent: Int = 30, exactFails: Bool = false) {
        self.highlightPercent = highlightPercent
        self.exactFails = exactFails
    }

    var snapshot: Snapshot { Snapshot(approximate: approximate, exact: exact) }

    func approximate(_ item: PhotoItem) -> QualityCueEvidence? {
        approximate.append(item.displayName)
        return QualityCueEvidence(item: item, analysis: HistogramAnalysis(bins: [], sampleCount: 100,
            shadowCount: 1, highlightCount: highlightPercent, width: 320, height: 240),
            source: .renderedPreview, isApproximate: true)
    }
    func exact(_ item: PhotoItem) async -> QualityCueEvidence {
        exact.append(item.displayName)
        while heldExact.contains(item.displayName) {
            if Task.isCancelled {
                retiredExact.append(item.displayName)
                return QualityCueEvidence(item: item, analysis: nil, source: .renderedPreview)
            }
            try? await Task.sleep(for: .milliseconds(2))
        }
        let analysis = exactFails ? nil : HistogramAnalysis(bins: [], sampleCount: 100, shadowCount: 2,
            highlightCount: Self.exactHighlights, width: 1_024, height: 768)
        return QualityCueEvidence(item: item, analysis: analysis, source: .renderedPreview)
    }

    func rest() {
        let total = approximate.count + exact.count
        if restBoundaries.last != total { restBoundaries.append(total) }
    }
}
