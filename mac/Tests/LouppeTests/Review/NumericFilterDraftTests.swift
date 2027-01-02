import AppKit
import SwiftUI
import XCTest
@testable import Louppe

@MainActor
final class NumericFilterDraftTests: XCTestCase {
    func testOneEditedEndpointPreservesUntouchedPreciseValueAndDisabledRangeUsesAvailableBounds() throws {
        let lower = try XCTUnwrap(NumericFilterRangeDraft.resolve(
            available: 5...30, currentFrom: 10.2, currentTo: 20.8, isEnabled: true,
            fromText: "12", toText: "21", editedFrom: true, editedTo: false,
            parse: Double.init, snap: { value, _ in value }))
        XCTAssertEqual(lower.from, 12)
        XCTAssertEqual(lower.to, 20.8)
        let upper = try XCTUnwrap(NumericFilterRangeDraft.resolve(
            available: 5...30, currentFrom: 10.2, currentTo: 20.8, isEnabled: true,
            fromText: "10", toText: "19", editedFrom: false, editedTo: true,
            parse: Double.init, snap: { value, _ in value }))
        XCTAssertEqual(upper.from, 10.2)
        XCTAssertEqual(upper.to, 19)
        let disabled = try XCTUnwrap(NumericFilterRangeDraft.resolve(
            available: 5...30, currentFrom: 0, currentTo: 0, isEnabled: false,
            fromText: "12", toText: "garbage", editedFrom: true, editedTo: false,
            parse: Double.init, snap: { value, _ in value }))
        XCTAssertEqual(disabled.from, 12)
        XCTAssertEqual(disabled.to, 30)
    }

    func testOpeningWaitingAndClosingRealFilterPreservesAllPreciseCutoffs() async throws {
        _ = NSApplication.shared
        let store = SessionStore()
        store.items = [makeItem("min", duration: 5, aperture: 1.4, shutter: 0.000123, iso: 100, fps: 24),
                       makeItem("max", duration: 30, aperture: 16, shutter: 2, iso: 10_000, fps: 120)]
        store.rebuildDerivedDataForTesting()
        var filter = store.filter
        filter.duration.isEnabled = true; filter.duration.from = 10.2; filter.duration.to = 20.8
        filter.aperture.isEnabled = true; filter.aperture.from = 2.1234; filter.aperture.to = 8.789
        filter.shutter.isEnabled = true; filter.shutter.from = 0.003123; filter.shutter.to = 0.008765
        filter.iso.isEnabled = true; filter.iso.from = 123; filter.iso.to = 321
        filter.videoFrameRate.isEnabled = true; filter.videoFrameRate.from = 29.970029; filter.videoFrameRate.to = 59.940059
        store.filter = filter
        let expected = store.filter
        let host = NSHostingView(rootView: AnyView(FilterView(store: store)))
        host.frame = NSRect(x: 0, y: 0, width: 430, height: 650)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        window.orderBack(nil)
        defer { window.orderOut(nil); window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(230))
        XCTAssertEqual(store.filter, expected, "draft initialization must not schedule destructive rounding")
        host.rootView = AnyView(Color.clear)
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(store.filter, expected, "closing without typing must leave exact cutoffs untouched")
    }

    private func makeItem(_ id: String, duration: Double, aperture: Double,
                          shutter: Double, iso: Double, fps: Double) -> PhotoItem {
        PhotoItem(id: id, primaryURL: URL(fileURLWithPath: "/private/tmp/\(UUID())/\(id).mov"),
            pairedURL: nil, captureDate: nil, cameraModel: nil, lensModel: nil,
            aperture: aperture, shutterSpeed: shutter, iso: iso, mediaKind: .video,
            duration: duration, videoFrameRate: fps, videoIsPlayable: true, fileSize: 1)
    }
}
