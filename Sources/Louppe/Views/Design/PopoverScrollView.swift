import AppKit
import SwiftUI

/// Scrolling content inside a toolbar popover. Rows end on the scaffold's
/// content edge; the native vertical scroller uses the 14-point margin beside
/// them. AppKit keeps that scroller on the physical right even in
/// right-to-left layouts, so the gutter follows the physical edge.
struct PopoverScrollView<Content: View>: View {
    /// A small scroller fits the margin: 13 points when always shown.
    static var scrollerSize: NSControl.ControlSize { .small }

    @Environment(\.layoutDirection) private var layoutDirection
    /// The style of the scroller AppKit actually installed.
    @State private var scrollerStyle = NSScroller.preferredScrollerStyle
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        let edge: Edge.Set = layoutDirection == .rightToLeft ? .leading : .trailing
        ScrollView {
            content.background(PopoverScrollerConfigurator(size: Self.scrollerSize) { style in
                if scrollerStyle != style { scrollerStyle = style }
            })
        }
        .contentMargins(edge, contentInset, for: .scrollContent)
        // Overlay scrollers sit at the popover edge; legacy ones at the clip's.
        .contentMargins(edge, scrollerStyle == .legacy ? contentInset : 0, for: .scrollIndicators)
        .padding(edge, -CompactToolbarPopoverMetrics.margin)
    }

    /// An overlay scroller floats over the margin. For an always-shown one,
    /// SwiftUI reserves the regular legacy width (17 points) whatever the
    /// scroller's size, so the margin gives back what the small one leaves.
    private var contentInset: CGFloat {
        let scroller = scrollerStyle == .legacy
            ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
        return CompactToolbarPopoverMetrics.margin - scroller
    }
}

/// Sizes the enclosing NSScrollView's own vertical scroller and reports its
/// style, which AppKit changes when Show scroll bars changes in System Settings.
private struct PopoverScrollerConfigurator: NSViewRepresentable {
    let size: NSControl.ControlSize
    let styleChanged: (NSScroller.Style) -> Void

    func makeNSView(context: Context) -> Configurator { Configurator() }

    func updateNSView(_ nsView: Configurator, context: Context) {
        nsView.size = size
        nsView.styleChanged = styleChanged
        nsView.bind()
    }

    final class Configurator: NSView {
        var size: NSControl.ControlSize = .regular
        var styleChanged: ((NSScroller.Style) -> Void)?
        private weak var scrollView: NSScrollView?
        private var observation: NSKeyValueObservation?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            bind()
            // SwiftUI may install the scroll view around this view later in
            // the first update pass.
            DispatchQueue.main.async { [weak self] in self?.bind() }
        }

        func bind() {
            guard let enclosing = enclosingScrollView else { return }
            if scrollView !== enclosing {
                scrollView = enclosing
                observation = enclosing.observe(\.scrollerStyle) { [weak self] _, _ in
                    // Report after AppKit finishes restyling, outside SwiftUI's update.
                    DispatchQueue.main.async { self?.apply() }
                }
            }
            apply()
        }

        private func apply() {
            guard let scrollView else { return }
            if let scroller = scrollView.verticalScroller, scroller.controlSize != size {
                scroller.controlSize = size
                scrollView.tile()
            }
            let style = scrollView.scrollerStyle
            DispatchQueue.main.async { [weak self] in self?.styleChanged?(style) }
        }
    }
}
