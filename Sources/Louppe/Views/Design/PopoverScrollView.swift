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
    /// Whether an always-shown (legacy) scroller is on screen and takes width
    /// from the content. AppKit hides it while the content fits.
    @State private var reservesScroller = NSScroller.preferredScrollerStyle == .legacy
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        let edge: Edge.Set = layoutDirection == .rightToLeft ? .leading : .trailing
        ScrollView {
            content.background(PopoverScrollerConfigurator(size: Self.scrollerSize) { reserves in
                if reservesScroller != reserves { reservesScroller = reserves }
            })
        }
        .contentMargins(edge, contentInset, for: .scrollContent)
        // Overlay scrollers sit at the popover edge; legacy ones at the clip's.
        .contentMargins(edge, reservesScroller ? contentInset : 0, for: .scrollIndicators)
        .padding(edge, -CompactToolbarPopoverMetrics.margin)
    }

    /// An overlay scroller floats over the margin. For an always-shown one,
    /// SwiftUI reserves the regular legacy width (17 points) whatever the
    /// scroller's size, so the margin gives back what the small one leaves.
    /// A hidden one reserves nothing, so the full margin stays.
    private var contentInset: CGFloat {
        let scroller = reservesScroller
            ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
        return CompactToolbarPopoverMetrics.margin - scroller
    }
}

/// Sizes the enclosing NSScrollView's own vertical scroller and reports
/// whether an always-shown one is visible. AppKit changes the style when Show
/// scroll bars changes in System Settings, and hides a legacy scroller while
/// the content fits (Filter with its sections collapsed).
private struct PopoverScrollerConfigurator: NSViewRepresentable {
    let size: NSControl.ControlSize
    let reservesChanged: (Bool) -> Void

    func makeNSView(context: Context) -> Configurator { Configurator() }

    func updateNSView(_ nsView: Configurator, context: Context) {
        nsView.size = size
        nsView.reservesChanged = reservesChanged
        nsView.bind()
    }

    final class Configurator: NSView {
        var size: NSControl.ControlSize = .regular
        var reservesChanged: ((Bool) -> Void)?
        private weak var scrollView: NSScrollView?
        private weak var scroller: NSScroller?
        private var observation: NSKeyValueObservation?
        private var visibility: NSKeyValueObservation?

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
            let current = scrollView.verticalScroller
            if let current, current.controlSize != size {
                current.controlSize = size
                scrollView.tile()
            }
            if scroller !== current {
                // A style change installs a new scroller.
                scroller = current
                visibility = current?.observe(\.isHidden) { [weak self] _, _ in
                    DispatchQueue.main.async { self?.apply() }
                }
            }
            let reserves = scrollView.scrollerStyle == .legacy && !(current?.isHidden ?? true)
            DispatchQueue.main.async { [weak self] in self?.reservesChanged?(reserves) }
        }
    }
}
