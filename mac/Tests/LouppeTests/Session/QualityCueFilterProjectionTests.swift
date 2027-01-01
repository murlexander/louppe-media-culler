import AppKit
import Foundation
import ImageIO
import XCTest
@testable import Louppe

/// Exercise the session's observable filtering contract. Expected membership
/// comes from deliberately distinct fixture conditions, not the cue cache.
@MainActor
final class QualityCueFilterProjectionTests: XCTestCase {
    func testEveryCueSubsetUsesORAcrossMixedMediaAndPrimaryOnlyPairs() async throws {
        let fixture = mixedFixture()
        let probe = CueProjectionProbe(statistics: [
            "H.JPG": [1: .init(highlights: 20)],
            "D.JPG": [1: .init(shadows: 20)],
            "BOTH.JPG": [1: .init(shadows: 20, highlights: 20)],
            "MISSING.JPG": [1: .unavailable]
        ])
        let store = makeStore(items: fixture, probe: probe)
        let before = fixture.flatMap(\.individualFiles).map(\.metadataSnapshot)
        try await measureAllSupportedPhotos(store)
        let conditions: [CameraQualityWarning.Kind: Set<String>] = [
            .highISO: ["I.JPG", "BOTH.JPG", "RAW.NEF", "UNSUPPORTED.unknown"],
            .slowShutter: ["S.JPG", "BOTH.JPG"],
            .highlightClipping: ["H.JPG", "BOTH.JPG"],
            .shadowClipping: ["D.JPG", "BOTH.JPG"]
        ]
        let kinds: [CameraQualityWarning.Kind] = [.highISO, .slowShutter, .highlightClipping, .shadowClipping]
        // Return through earlier combinations as well as visiting each once:
        // switching a warm projection must be as correct as its first use.
        for combination in Array(0..<16) + Array((0..<16).reversed()) {
            let selected = Set(kinds.enumerated().compactMap { index, kind in
                combination & (1 << index) != 0 ? kind : nil
            })
            store.filter.selectedQualityCues = selected
            let expected = selected.isEmpty ? Set(fixture.map(\.id))
                : selected.reduce(into: Set<String>()) { $0.formUnion(conditions[$1]!) }
            XCTAssertEqual(visibleIDs(store), fixture.map(\.id).filter(expected.contains),
                           "Wrong OR membership for \(selected)")
        }
        XCTAssertNil(store.qualityEvidence(for: fixture.first { $0.id == "UNSUPPORTED.unknown" }!))
        XCTAssertEqual(fixture.first { $0.id == "PAIR.NEF" }?.ratingState, .mixed)
        XCTAssertEqual(fixture.first { $0.id == "RAW.NEF" }?.ratingState, .mixed)
        XCTAssertEqual(fixture.flatMap(\.individualFiles).map(\.metadataSnapshot), before,
                       "Switching review cues must preserve every physical decision.")
    }

    func testArrivingEvidenceUpdatesWarmORProjectionWithoutRetargetingSelection() async throws {
        let items = [photo("A.JPG", order: 0, iso: 6_400),
                     photo("B.JPG", order: 1), photo("C.JPG", order: 2)]
        let probe = CueProjectionProbe(statistics: [
            "B.JPG": [1: .init(highlights: 20)], "C.JPG": [1: .init(shadows: 20)]
        ], deferred: true)
        let store = makeStore(items: items, probe: probe)
        store.filter.selectedQualityCues = [.highISO, .highlightClipping]
        XCTAssertEqual(visibleIDs(store), ["A.JPG"])
        store.setSelection([0])
        store.startQualityCueAnalysis()
        try await waitUntil { await probe.totalCalls == 2 }
        await probe.release(["A.JPG", "B.JPG"])
        try await waitUntil { visibleIDs(store) == ["A.JPG", "B.JPG"] }
        XCTAssertEqual(store.currentIndex, 0)
        XCTAssertEqual(store.selectedIndices, [0])
        store.filter.selectedQualityCues = [.shadowClipping]
        XCTAssertTrue(store.visibleIndices.isEmpty)
        XCTAssertTrue(store.selectedIndices.isEmpty)
        await probe.release(["C.JPG"])
        try await waitUntil { visibleIDs(store) == ["C.JPG"] }
        XCTAssertEqual(store.currentIndex, 0, "Asynchronous completion must not choose a different current photo.")
        XCTAssertNil(store.currentItem)
        XCTAssertTrue(store.effectiveSelection.isEmpty)
        store.rate(.yes)
        XCTAssertEqual(store.items.map(\.rating), [.undecided, .undecided, .undecided])
        store.toggleSelection(of: 2)
        XCTAssertEqual(store.selectedIndices, [2], "Command-click must not seed a hidden current photo")
        XCTAssertEqual(store.effectiveSelection, [2])
        XCTAssertEqual(store.currentIndex, 2)
        XCTAssertEqual(store.currentItem?.id, "C.JPG")
        XCTAssertEqual(store.cleanUpCounts(for: .selection).photos, 1)
        store.rate(.no)
        XCTAssertEqual(store.items.map(\.rating), [.undecided, .undecided, .no])
        XCTAssertEqual(store.cleanUpCounts(for: .selection).photos, 1)
        store.filter.selectedQualityCues = [.highISO, .shadowClipping]
        XCTAssertEqual(visibleIDs(store), ["A.JPG", "C.JPG"])
        store.filter.selectedQualityCues = [.highlightClipping]
        XCTAssertEqual(visibleIDs(store), ["B.JPG"])
    }

    func testSameIDReplacementAndReorderingDiscardWarmProjectionUntilFreshEvidence() async throws {
        let original = [photo("A.JPG", order: 0, iso: 6_400), photo("B.JPG", order: 1)]
        let probe = CueProjectionProbe(statistics: [
            "A.JPG": [1: .init(highlights: 20), 2: .init(highlights: 30)],
            "B.JPG": [1: .init(), 2: .init()]
        ])
        let store = makeStore(items: original, probe: probe)
        try await measureAllSupportedPhotos(store)
        store.filter.selectedQualityCues = [.highlightClipping]
        XCTAssertEqual(visibleIDs(store), ["A.JPG"])
        store.filter.selectedQualityCues = [.highISO]
        XCTAssertEqual(visibleIDs(store), ["A.JPG"])
        store.pauseQualityCueAnalysis(userInitiated: true)
        store.items = [photo("B.JPG", order: 0, iso: 12_800, bytes: 2),
                       photo("A.JPG", order: 1, bytes: 2)]
        store.rebuildDerivedDataForTesting()
        XCTAssertEqual(visibleIDs(store), ["B.JPG"], "Immutable camera metadata must follow the replacement, not its old ID/index.")
        store.filter.selectedQualityCues = [.highlightClipping]
        XCTAssertTrue(store.visibleIndices.isEmpty, "The replacement cannot inherit an old file's image evidence.")
        XCTAssertNil(store.qualityEvidence(for: original[0]))
        XCTAssertNil(store.qualityEvidence(for: store.items[0]))
        store.resumeQualityCueAnalysis()
        try await waitUntil { store.qualityCueEvidence.count == 2 && visibleIDs(store) == ["A.JPG"] }
        XCTAssertNil(store.qualityEvidence(for: original[0]))
        XCTAssertNotNil(store.qualityEvidence(for: store.items[1]))
        store.filter.selectedQualityCues = [.highISO]
        XCTAssertEqual(visibleIDs(store), ["B.JPG"])
        store.filter.selectedQualityCues = [.highISO, .highlightClipping]
        XCTAssertEqual(visibleIDs(store), ["B.JPG", "A.JPG"])
        let total = await probe.totalCalls
        XCTAssertEqual(total, 4)
    }

    func testOtherFiltersSortAndSelectionIntersectWarmCueMembership() async throws {
        let items = [
            photo("Z.JPG", order: 0, iso: 6_400, camera: "Camera A", rating: .yes, stars: .five, color: .red),
            photo("A.JPG", order: 1, camera: "Camera B", rating: .yes, stars: .four, color: .purple),
            photo("M.JPG", order: 2, iso: 6_400, camera: "Camera B", rating: .no, stars: .four, color: .purple),
            photo("P.JPG", order: 3, camera: "Camera B", rating: .yes, stars: .four, color: .purple)
        ]
        let probe = CueProjectionProbe(statistics: [
            "A.JPG": [1: .init(highlights: 20)], "P.JPG": [1: .init(highlights: 20)]
        ])
        let store = makeStore(items: items, probe: probe)
        try await measureAllSupportedPhotos(store)
        store.filter.selectedQualityCues = [.highISO, .highlightClipping]
        store.sort = PhotoSort(key: .name, ascending: true)
        XCTAssertEqual(visibleIDs(store), ["A.JPG", "M.JPG", "P.JPG", "Z.JPG"])
        store.currentIndex = 3
        store.setSelection([1, 3])
        store.sort = PhotoSort(key: .name, ascending: false)
        XCTAssertEqual(visibleIDs(store), ["Z.JPG", "P.JPG", "M.JPG", "A.JPG"])
        XCTAssertEqual(store.selectedIndices, [1, 3])
        XCTAssertEqual(store.currentItem?.id, "P.JPG")
        store.filter.excludedDecisionStates = [.no]
        XCTAssertEqual(visibleIDs(store), ["Z.JPG", "P.JPG", "A.JPG"])
        store.filter.excludedColorStates = [.label(.red)]
        XCTAssertEqual(visibleIDs(store), ["P.JPG", "A.JPG"])
        store.filter.excludedColorStates = []
        store.filter.excludedStarStates = [.stars(.five)]
        XCTAssertEqual(visibleIDs(store), ["P.JPG", "A.JPG"])
        store.filter.excludedStarStates = []
        store.filter.excludedCameras = ["Camera A"]
        XCTAssertEqual(visibleIDs(store), ["P.JPG", "A.JPG"])
        store.filter.searchText = "A.JPG"
        try await waitUntil { visibleIDs(store) == ["A.JPG"] }
        XCTAssertEqual(store.selectedIndices, [1])
        XCTAssertEqual(store.currentItem?.id, "A.JPG", "Surviving explicit selection owns the current photo after filtering.")
        store.filter.selectedQualityCues = [.highISO]
        XCTAssertTrue(store.visibleIndices.isEmpty, "Cue switching must preserve every other active criterion.")
        XCTAssertTrue(store.selectedIndices.isEmpty)
        var reset = PhotoFilter()
        reset.selectedQualityCues = [.highlightClipping]
        store.filter = reset
        store.sort = PhotoSort(key: .captureDate, ascending: false)
        XCTAssertEqual(visibleIDs(store), ["P.JPG", "A.JPG"])
        store.filter.excludedMediaKinds = [.photo]
        XCTAssertTrue(store.visibleIndices.isEmpty)
        store.filter.excludedMediaKinds = []
        XCTAssertEqual(visibleIDs(store), ["P.JPG", "A.JPG"])
    }

    private func makeStore(items: [PhotoItem], probe: CueProjectionProbe) -> SessionStore {
        let suite = "QualityCueFilterProjectionTests.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        CameraQualityWarningPreferences().save(to: defaults)
        let store = SessionStore(reviewDefaults: defaults,
            qualityCueMeasurement: { await probe.measure($0) },
            qualityCueRest: { _ in await Task.yield() })
        store.showMetadataPanel = false
        store.isGroupingEnabled = false
        store.items = items
        store.rebuildDerivedDataForTesting()
        store.phase = .ready
        addTeardownBlock {
            await MainActor.run { store.beginTerminationPreparation() }
            await probe.releaseAll()
            await MainActor.run { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        }
        return store
    }

    private func measureAllSupportedPhotos(_ store: SessionStore) async throws {
        let count = store.items.filter { $0.mediaKind == .photo && $0.isSupported }.count
        store.startQualityCueAnalysis()
        try await waitUntil { store.qualityCueEvidence.count == count && store.qualityCueCheckingIDs.isEmpty }
    }

    private func waitUntil(_ predicate: () async -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !(await predicate()), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(2))
        }
        guard await predicate() else {
            XCTFail("Cue projection did not reach the requested observable state.")
            throw CueProjectionTimeout.expired
        }
    }

    private func visibleIDs(_ store: SessionStore) -> [String] {
        store.visibleIndices.map { store.items[$0].id }
    }

    private func photo(_ id: String, order: Int, iso: Double? = 100, shutter: Double? = 0.001,
                       camera: String? = nil, rating: Rating = .undecided, stars: StarRating? = nil,
                       color: PhotoColorLabel? = nil, bytes: Int64 = 1, date: TimeInterval? = nil,
                       kind: MediaKind = .photo) -> PhotoItem {
        PhotoItem(primaryFile: PhotoFile(
            id: id, url: URL(fileURLWithPath: "/private/tmp/louppe-cue-projection-synthetic/\(id)"),
            captureDate: Date(timeIntervalSince1970: date ?? 1_000 + Double(order)),
            cameraModel: camera, lensModel: nil, shutterSpeed: shutter, iso: iso,
            mediaKind: kind, fileSize: bytes, rating: rating, starRating: stars, colorLabel: color))
    }

    private func mixedFixture() -> [PhotoItem] {
        var items = [photo("I.JPG", order: 0, iso: 6_400),
                     photo("S.JPG", order: 1, shutter: 1.0 / 30),
                     photo("H.JPG", order: 2), photo("D.JPG", order: 3),
                     photo("BOTH.JPG", order: 4, iso: 12_800, shutter: 1.0 / 15),
                     photo("CLEAR.JPG", order: 5)]
        let rawNoCue = photo("PAIR.NEF", order: 6, rating: .yes).primaryFile
        let jpegCue = photo("PAIR.JPG", order: 6, iso: 12_800, shutter: 1, rating: .no).primaryFile
        items.append(PhotoItem(primaryFile: rawNoCue, pairedFile: jpegCue))
        let rawCue = photo("RAW.NEF", order: 7, iso: 6_400, rating: .no).primaryFile
        let jpegNoCue = photo("RAW.JPG", order: 7, rating: .yes).primaryFile
        items.append(PhotoItem(primaryFile: rawCue, pairedFile: jpegNoCue))
        items.append(contentsOf: [photo("UNSUPPORTED.unknown", order: 8, iso: 6_400),
                                 photo("MOVIE.MOV", order: 9, iso: 12_800, shutter: 1, kind: .video),
                                 photo("SOUND.WAV", order: 10, iso: 12_800, shutter: 1, kind: .audio),
                                 photo("NOTE.txt", order: 11, iso: 12_800, shutter: 1, kind: .text),
                                 photo("MISSING.JPG", order: 12, iso: nil, shutter: nil)])
        return items
    }

    private func defaults() -> UserDefaults {
        let name = "QualityCueSessionTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return defaults
    }

    private func cuePhoto(_ name: String, iso: Double? = 100, shutter: Double? = 0.001,
                       rating: Rating = .undecided, bytes: Int64 = 1) -> PhotoItem {
        PhotoItem(primaryFile: PhotoFile(
            id: name, url: URL(fileURLWithPath: "/private/tmp/\(name)"),
            captureDate: Date(timeIntervalSince1970: 100), cameraModel: "Camera",
            lensModel: nil, shutterSpeed: shutter, iso: iso, fileSize: bytes, rating: rating
        ))
    }

    func testLegacySplitPreservesDisabledFlagsAndExactCutoffOnce() {
        let defaults = defaults()
        defaults.set(false, forKey: CameraQualityWarningPreferences.Keys.isClippingEnabled)
        defaults.set(7.123456789, forKey: CameraQualityWarningPreferences.Keys.clippingPercentageThreshold)
        var migrated = CameraQualityWarningPreferences.load(from: defaults)
        XCTAssertFalse(migrated.isHighlightClippingEnabled)
        XCTAssertFalse(migrated.isShadowClippingEnabled)
        XCTAssertEqual(migrated.highlightPercentageThreshold, 7.123456789)
        XCTAssertEqual(migrated.shadowPercentageThreshold, 7.123456789)
        migrated.isHighlightClippingEnabled = true
        migrated.highlightPercentageThreshold = 12.5
        migrated.save(to: defaults)
        XCTAssertEqual(CameraQualityWarningPreferences.load(from: defaults), migrated)
        XCTAssertEqual(CameraQualityWarningPreferences.load(from: defaults).shadowPercentageThreshold, 7.123456789)
    }

    func testAnyCueIntersectsDecisionAndPartialBurstMembership() async throws {
        let store = SessionStore(reviewDefaults: defaults(), qualityCueMeasurement: { item in
            QualityCueEvidence(item: item, analysis: HistogramAnalysis(bins: [], sampleCount: 100,
                shadowCount: 0, highlightCount: item.id == "B.JPG" ? 20 : 0), source: .renderedPreview)
        })
        store.items = [cuePhoto("A.JPG", iso: 6400, rating: .yes), cuePhoto("B.JPG", rating: .yes),
                       cuePhoto("C.JPG", rating: .no)]
        store.phase = .ready
        store.showMetadataPanel = false
        store.rebuildDerivedDataForTesting()
        store.startQualityCueAnalysis()
        try await waitUntil { store.qualityCueEvidence.count == 3 }
        store.filter.selectedQualityCues = [.highISO, .highlightClipping]
        XCTAssertEqual(store.visibleIndices, [0, 1])
        store.filter.excludedDecisionStates = [.yes]
        XCTAssertTrue(store.visibleIndices.isEmpty)
        store.filter.excludedDecisionStates = []
        store.filter.searchText = "B.JPG"
        // Search is deliberately debounced.
        try await waitUntil { store.visibleIndices == [1] }
        store.enterGroupedReview(.captureBursts)
        try await waitUntil { store.groupedReviewMode == .captureBursts }
        XCTAssertEqual(store.visibleIndices, [1])
        XCTAssertTrue(store.visibleGroups.first?.title?.contains("1 of 3 shown") == true)
        XCTAssertEqual(store.items.map(\.rating), [.yes, .yes, .no])
    }

    func testBackgroundMatchesNeverRateTheHiddenCurrentPhoto() async throws {
        let gate = MeasurementGate()
        let store = SessionStore(reviewDefaults: defaults(), qualityCueMeasurement: { item in
            _ = await gate.measure(item)
            return QualityCueEvidence(item: item, analysis: HistogramAnalysis(bins: [], sampleCount: 100,
                shadowCount: 0, highlightCount: item.id == "B.JPG" ? 50 : 0), source: .renderedPreview)
        })
        store.items = [cuePhoto("A.JPG"), cuePhoto("B.JPG")]
        store.phase = .ready
        store.rebuildDerivedDataForTesting()
        store.filter.selectedQualityCues = [.highlightClipping]
        XCTAssertTrue(store.visibleIndices.isEmpty)
        store.startQualityCueAnalysis()
        await gate.release()
        try await waitUntil { store.visibleIndices == [1] }
        XCTAssertEqual(store.currentIndex, 0, "completion must not select a different cuePhoto")
        XCTAssertNil(store.currentItem, "a hidden current index must not appear in Gallery or Info")
        XCTAssertTrue(store.effectiveSelection.isEmpty)
        store.rate(.yes)
        XCTAssertEqual(store.items.map(\.rating), [.undecided, .undecided])
        store.setIndex(1)
        XCTAssertEqual(store.currentItem?.id, "B.JPG")
    }

    func testMixedPairFiltersUsePrimaryEvidenceAndPreservePhysicalDecisions() {
        let raw = PhotoFile(id: "A.NEF", url: URL(fileURLWithPath: "/private/tmp/A.NEF"),
            captureDate: nil, cameraModel: nil, lensModel: nil, iso: 12800, fileSize: 1, rating: .yes)
        let jpeg = PhotoFile(id: "A.JPG", url: URL(fileURLWithPath: "/private/tmp/A.JPG"),
            captureDate: nil, cameraModel: nil, lensModel: nil, iso: 100, fileSize: 1, rating: .no)
        let store = SessionStore(reviewDefaults: defaults())
        store.items = [PhotoItem(primaryFile: raw, pairedFile: jpeg)]
        store.phase = .ready
        store.rebuildDerivedDataForTesting()
        store.filter.selectedQualityCues = [.highISO]
        XCTAssertEqual(store.visibleIndices, [0])
        XCTAssertEqual(store.items[0].ratingState, .mixed)
        store.filter.excludedDecisionStates = [.mixed]
        XCTAssertTrue(store.visibleIndices.isEmpty)
        XCTAssertEqual(raw.rating, .yes)
        XCTAssertEqual(jpeg.rating, .no)
    }

    func testRealFolderHistogramWithInfoClosedLeavesOriginalsAndRatingsIntact() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("LouppeQuality-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var originals: [URL: Data] = [:]
        for (name, component) in [("White.png", UInt8(255)), ("Black.png", UInt8(0)), ("Gray.png", UInt8(128))] {
            let url = folder.appendingPathComponent(name)
            let bytes = Data(repeating: component, count: 32 * 32 * 3)
            let image = try XCTUnwrap(CGImage(width: 32, height: 32, bitsPerComponent: 8,
                bitsPerPixel: 24, bytesPerRow: 96, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(rawValue: 0), provider: CGDataProvider(data: bytes as CFData)!,
                decode: nil, shouldInterpolate: false, intent: .defaultIntent))
            let output = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
            CGImageDestinationAddImage(output, image, nil)
            XCTAssertTrue(CGImageDestinationFinalize(output))
            originals[url] = try Data(contentsOf: url)
        }
        let scanned = try FolderScanner.scan(folder, progress: { _ in })
        let store = SessionStore(reviewDefaults: defaults())
        store.items = scanned
        store.phase = .ready
        store.showMetadataPanel = false
        store.rebuildDerivedDataForTesting()
        store.startQualityCueAnalysis()
        try await waitUntil { store.qualityCueEvidence.count == 3 }
        store.filter.selectedQualityCues = [.highlightClipping]
        XCTAssertEqual(store.visibleIndices.map { store.items[$0].displayName }, ["White.png"])
        store.filter.selectedQualityCues = [.shadowClipping]
        XCTAssertEqual(store.visibleIndices.map { store.items[$0].displayName }, ["Black.png"])
        XCTAssertEqual(store.items.map(\.rating), [.undecided, .undecided, .undecided])
        for (url, data) in originals { XCTAssertEqual(try Data(contentsOf: url), data) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent(".louppe_session.json").path))
    }
}

private enum CueProjectionTimeout: Error { case expired }

private struct CueProjectionStatistics: Sendable {
    var shadows = 0
    var highlights = 0
    var available = true
    static let unavailable = Self(available: false)
}

private actor CueProjectionProbe {
    private let statistics: [String: [Int64: CueProjectionStatistics]]
    private let deferred: Bool
    private var released = Set<String>()
    private var allowFuture = false
    private var waiters: [String: [CheckedContinuation<Void, Never>]] = [:]
    private(set) var totalCalls = 0

    init(statistics: [String: [Int64: CueProjectionStatistics]] = [:], deferred: Bool = false) {
        self.statistics = statistics
        self.deferred = deferred
    }

    func measure(_ item: PhotoItem) async -> QualityCueEvidence {
        totalCalls += 1
        if deferred && !allowFuture && !released.contains(item.id) {
            await withCheckedContinuation { waiters[item.id, default: []].append($0) }
        }
        let value = statistics[item.id]?[item.fileSize] ?? .init()
        return QualityCueEvidence(item: item,
            analysis: value.available ? HistogramAnalysis(bins: [], sampleCount: 100,
                shadowCount: value.shadows, highlightCount: value.highlights, width: 10, height: 10) : nil,
            source: item.isRaw ? .rawDecode : .renderedPreview)
    }

    func release(_ ids: Set<String>) {
        released.formUnion(ids)
        for id in ids {
            let continuations = waiters.removeValue(forKey: id) ?? []
            for continuation in continuations { continuation.resume() }
        }
    }

    func releaseAll() {
        allowFuture = true
        let pending = waiters
        waiters.removeAll()
        for continuations in pending.values {
            for continuation in continuations { continuation.resume() }
        }
    }
}

private actor MeasurementGate {
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var released = false
    func measure(_ item: PhotoItem) async -> QualityCueEvidence {
        if !released { await withCheckedContinuation { waiters.append($0) } }
        return QualityCueEvidence(item: item, analysis: HistogramAnalysis(bins: [], sampleCount: 100,
            shadowCount: 0, highlightCount: 0), source: .renderedPreview)
    }
    func release() {
        released = true
        for waiter in waiters { waiter.resume() }
        waiters = []
    }
}
