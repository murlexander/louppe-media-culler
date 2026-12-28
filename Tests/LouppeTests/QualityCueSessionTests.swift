import XCTest
import AppKit
import ImageIO
@testable import Louppe

@MainActor
final class QualityCueSessionTests: XCTestCase {
    private func defaults() -> UserDefaults {
        let name = "QualityCueSessionTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return defaults
    }

    private func photo(_ name: String, iso: Double? = 100, shutter: Double? = 0.001,
                       rating: Rating = .undecided, bytes: Int64 = 1) -> PhotoItem {
        PhotoItem(primaryFile: PhotoFile(
            id: name, url: URL(fileURLWithPath: "/private/tmp/\(name)"),
            captureDate: Date(timeIntervalSince1970: 100), cameraModel: "Camera",
            lensModel: nil, shutterSpeed: shutter, iso: iso, fileSize: bytes, rating: rating
        ))
    }

    private func waitUntil(_ predicate: () -> Bool) async {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !predicate(), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(predicate())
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
        store.items = [photo("A.JPG", iso: 6400, rating: .yes), photo("B.JPG", rating: .yes),
                       photo("C.JPG", rating: .no)]
        store.phase = .ready
        store.showMetadataPanel = false
        store.rebuildDerivedDataForTesting()
        store.startQualityCueAnalysis()
        await waitUntil { store.qualityCueEvidence.count == 3 }
        store.filter.selectedQualityCues = [.highISO, .highlightClipping]
        XCTAssertEqual(store.visibleIndices, [0, 1])
        store.filter.excludedDecisionStates = [.yes]
        XCTAssertTrue(store.visibleIndices.isEmpty)
        store.filter.excludedDecisionStates = []
        store.filter.searchText = "B.JPG"
        // Search is deliberately debounced.
        await waitUntil { store.visibleIndices == [1] }
        store.enterGroupedReview(.captureBursts)
        await waitUntil { store.groupedReviewMode == .captureBursts }
        XCTAssertEqual(store.visibleIndices, [1])
        XCTAssertTrue(store.visibleGroups.first?.title?.contains("1 of 3 shown") == true)
        XCTAssertEqual(store.items.map(\.rating), [.yes, .yes, .no])
    }

    func testBackgroundMatchesNeverRateTheHiddenCurrentPhoto() async {
        let gate = MeasurementGate()
        let store = SessionStore(reviewDefaults: defaults(), qualityCueMeasurement: { item in
            _ = await gate.measure(item)
            return QualityCueEvidence(item: item, analysis: HistogramAnalysis(bins: [], sampleCount: 100,
                shadowCount: 0, highlightCount: item.id == "B.JPG" ? 50 : 0), source: .renderedPreview)
        })
        store.items = [photo("A.JPG"), photo("B.JPG")]
        store.phase = .ready
        store.rebuildDerivedDataForTesting()
        store.filter.selectedQualityCues = [.highlightClipping]
        XCTAssertTrue(store.visibleIndices.isEmpty)
        store.startQualityCueAnalysis()
        await gate.release()
        await waitUntil { store.visibleIndices == [1] }
        XCTAssertEqual(store.currentIndex, 0, "completion must not select a different photo")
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
        XCTAssertEqual(store.qualityCues(for: store.items[0]).first?.source, .cameraMetadata)
        store.filter.excludedDecisionStates = [.mixed]
        XCTAssertTrue(store.visibleIndices.isEmpty)
        XCTAssertEqual(raw.rating, .yes)
        XCTAssertEqual(jpeg.rating, .no)
    }

    func testPreferencesNotificationsFromWorkersReachMainActor() async {
        let defaults = defaults()
        let store = SessionStore(reviewDefaults: defaults)
        defaults.set(21.125, forKey: CameraQualityWarningPreferences.Keys.highlightPercentageThreshold)
        await Task.detached {
            NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: nil)
        }.value
        await waitUntil { store.qualityCuePreferences.highlightPercentageThreshold == 21.125 }
        XCTAssertEqual(store.qualityCuePreferences.shadowPercentageThreshold, 10)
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
        await waitUntil { store.qualityCueEvidence.count == 3 }
        store.filter.selectedQualityCues = [.highlightClipping]
        XCTAssertEqual(store.visibleIndices.map { store.items[$0].displayName }, ["White.png"])
        store.filter.selectedQualityCues = [.shadowClipping]
        XCTAssertEqual(store.visibleIndices.map { store.items[$0].displayName }, ["Black.png"])
        XCTAssertEqual(store.items.map(\.rating), [.undecided, .undecided, .undecided])
        for (url, data) in originals { XCTAssertEqual(try Data(contentsOf: url), data) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent(".louppe_session.json").path))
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
