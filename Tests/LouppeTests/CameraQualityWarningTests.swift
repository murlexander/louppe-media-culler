import XCTest
import AppKit
@testable import Louppe

final class CameraQualityWarningTests: XCTestCase {
    private var defaults: UserDefaults!
    private var defaultsSuiteName: String!

    override func setUp() {
        super.setUp()
        defaultsSuiteName = "CameraQualityWarningTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: defaultsSuiteName)
        defaults.removePersistentDomain(forName: defaultsSuiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: defaultsSuiteName)
        defaults = nil
        defaultsSuiteName = nil
        super.tearDown()
    }

    func testInvalidStoredThresholdsSafelyUseDefaults() {
        defaults.set(-1, forKey: CameraQualityWarningPreferences.Keys.highISOThreshold)
        defaults.set(0, forKey: CameraQualityWarningPreferences.Keys.slowShutterThreshold)
        defaults.set(101, forKey: CameraQualityWarningPreferences.Keys.clippingPercentageThreshold)

        let preferences = CameraQualityWarningPreferences.load(from: defaults)

        XCTAssertEqual(
            preferences.highISOThreshold,
            CameraQualityWarningPreferences.defaultHighISOThreshold
        )
        XCTAssertEqual(
            preferences.slowShutterThreshold,
            CameraQualityWarningPreferences.defaultSlowShutterThreshold,
            accuracy: 0.000_001
        )
        XCTAssertEqual(
            preferences.clippingPercentageThreshold,
            CameraQualityWarningPreferences.defaultClippingPercentageThreshold
        )
    }

    func testThresholdBoundariesProduceClearWarnings() {
        let item = photo(iso: 6_400, shutter: 1.0 / 30.0)
        let warnings = CameraQualityWarning.warnings(
            for: item,
            analysis: analysis(shadows: 10, highlights: 10),
            preferences: CameraQualityWarningPreferences()
        )

        XCTAssertEqual(
            warnings.map(\.kind),
            [.highISO, .slowShutter, .highlightClipping, .shadowClipping]
        )
        XCTAssertEqual(
            warnings[0].detail,
            "ISO 6400 (warning at ISO 6400 or above)"
        )
        XCTAssertEqual(
            warnings[1].detail,
            "1/30s (warning at 1/30s or slower)"
        )
        XCTAssertEqual(
            warnings[2].detail,
            "10% near white (warning at 10% or more)"
        )
        XCTAssertTrue(
            warnings[2].accessibilityLabel.contains("Rendered image estimate")
        )
        XCTAssertEqual(
            warnings[2].source,
            .histogram(.renderedPreview)
        )
    }

    private func photo(iso: Double?, shutter: Double?) -> PhotoItem {
        PhotoItem(
            id: "photo.JPG",
            primaryURL: URL(fileURLWithPath: "/tmp/photo.JPG"),
            pairedURL: nil,
            captureDate: nil,
            cameraModel: "Camera",
            lensModel: nil,
            shutterSpeed: shutter,
            iso: iso,
            fileSize: 1
        )
    }

    private func analysis(shadows: Int, highlights: Int) -> HistogramAnalysis {
        HistogramAnalysis(
            bins: Array(repeating: 0, count: 256),
            sampleCount: 100,
            shadowCount: shadows,
            highlightCount: highlights
        )
    }
}
