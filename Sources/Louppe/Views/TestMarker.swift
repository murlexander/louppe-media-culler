#if LOUPPE_TEST_SEAMS
import SwiftUI

/// An inert view that lets mounted tests find a SwiftUI-drawn part, its frame
/// and what it showed. No release view: it adds nothing to accessibility and
/// takes no clicks.
struct TestMarker<Value>: NSViewRepresentable {
    let value: Value

    init(_ value: Value) { self.value = value }

    func makeNSView(context: Context) -> MarkerView { MarkerView(value) }
    func updateNSView(_ nsView: MarkerView, context: Context) { nsView.value = value }

    final class MarkerView: NSView {
        var value: Value

        init(_ value: Value) {
            self.value = value
            super.init(frame: .zero)
            setAccessibilityElement(false)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

/// Tells Gallery, Grid and the shared Info panel apart without counting the
/// scroll views SwiftUI happens to create.
typealias SessionRenderMarker = TestMarker<SessionPane>
enum SessionPane { case gallery, grid, metadata }

/// Mounted-pixel evidence that follows the actual thumbnail tile.
typealias ThumbnailRenderMarker = TestMarker<ThumbnailRender>
struct ThumbnailRender {
    let revision: PhotoContentRevision
    let hasImage: Bool
}

/// Placed-badge evidence for tile geometry.
typealias BrowserBadgeMarker = TestMarker<BrowserBadgeRole>

/// The Open in Maps button's frame.
typealias OpenInMapsTestMarker = TestMarker<Void>
#endif
