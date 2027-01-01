import AppKit
import SwiftUI

/// Floating Gallery zoom control. Fit is an explicit state; the slider shows
/// source-pixel magnification from 30% to 400% on a logarithmic scale.
struct PhotoZoomControl: View {
    @ObservedObject var store: SessionStore
    /// Fitted detail and fitted scale publish here, not on the store.
    @ObservedObject private var activity: GalleryActivity
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    /// The last scale shown, which stands in while a photo has none yet: Fit
    /// and Phone report theirs after layout, and a slider reset and switched
    /// off in between interrupts its knob and draws the whole pill twice.
    @State private var lastScale: CGFloat?

    static let height: CGFloat = 36 // The native macOS toolbar glass groups' height.
    static let bottomMargin: CGFloat = 16

    private let minimum = 0.30
    private let maximum = Double(ActualSizeGeometry.maximumZoom)

    init(store: SessionStore) {
        self.store = store
        activity = store.galleryActivity
    }

    private struct Look: Equatable {
        let isFit: Bool, scale: CGFloat?
        let reduceTransparency: Bool, contrast: ColorSchemeContrast

        var label: String { scale.map { "\(Int(($0 * 100).rounded()))%" } ?? "…" }
    }

    var body: some View {
        let scale = store.displayedPhotoZoomScale
        DrawnOnce(store: store, look: Look(isFit: store.zoomMode == .fit, scale: scale ?? lastScale,
                                           reduceTransparency: reduceTransparency, contrast: contrast)) { pill($0) }
            .equatable()
            .onChange(of: scale, initial: true) { _, scale in
                if let scale { lastScale = scale }
            }
            // A photo that fails or can't be measured ends in "…", also when
            // several pass by meanwhile.
            .task(id: scale == nil) {
                guard scale == nil else { return }
                try? await Task.sleep(for: .milliseconds(250))
                if !Task.isCancelled { lastScale = nil }
            }
    }

    private func pill(_ look: Look) -> some View {
        controls(look)
            .padding(.horizontal, 12)
            .frame(height: Self.height)
            .modifier(FloatingControlSurface(shape: Capsule(), reduceTransparency: look.reduceTransparency, contrast: look.contrast))
            .contentShape(Capsule())
            .background(ZoomFitDoubleClickSurface { store.zoomToFit() })
            .help(L10n.text("Double-click to fit"))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("photoZoomControl")
    }

    private func controls(_ look: Look) -> some View {
        HStack(spacing: 8) {
            Button { store.zoomToFit() } label: {
                Text(L10n.text("Fit"))
                    .frame(minWidth: 36, minHeight: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .tint(look.isFit ? Color.louppeAccent : .primary)
            .fontWeight(look.isFit ? .semibold : .regular)
            .accessibilityLabel(L10n.text("Fit photo in window"))
            .accessibilityAddTraits(look.isFit ? .isSelected : [])

            Slider(value: sliderValue(look.scale), in: 0...1)
                .tint(Color.louppeAccent)
                .frame(minWidth: 64, idealWidth: 120, maxWidth: 120)
                .disabled(look.scale == nil)
                .accessibilityLabel(L10n.text("Photo zoom"))
                .accessibilityValue(look.label)
                .help(L10n.text("Zoom from 30% to 400%. At 100%, one source pixel fills one display pixel."))

            PhotoZoomReadout(store: store, activity: activity, label: look.label)
        }
        .controlSize(.small)
    }

    private func sliderValue(_ scale: CGFloat?) -> Binding<Double> {
        Binding(
            get: {
                let scale = min(max(Double(scale ?? minimum), minimum), maximum)
                return log(scale / minimum) / log(maximum / minimum)
            },
            set: { fraction in
                // Still the previous photo's scale: a step from it isn't this photo's.
                guard store.displayedPhotoZoomScale != nil else { return }
                let clamped = min(max(fraction, 0), 1)
                let scale = minimum * pow(maximum / minimum, clamped)
                store.setPhotoZoomScale(CGFloat(scale))
            }
        )
    }
}

/// Shares the readout's space with the spinner while fitted detail loads. No
/// empty trailing slot, and no change to the pill or native input positions.
private struct PhotoZoomReadout: View {
    @ObservedObject var store: SessionStore
    @ObservedObject var activity: GalleryActivity
    let label: String

    var body: some View {
        ZStack {
            Text(label)
                .environment(\.layoutDirection, .leftToRight)
                .font(.caption.monospacedDigit())
                .opacity(isLoading ? 0 : 1)
                .accessibilityHidden(true) // The slider announces the value.
            ProgressView()
                .controlSize(.mini)
                .opacity(isLoading ? 1 : 0)
                .accessibilityLabel(L10n.text("Loading photo preview"))
                .accessibilityIdentifier("photoDetailLoading")
                .accessibilityHidden(!isLoading)
        }
        .frame(minWidth: 36)
        .fixedSize()
        .help(isLoading ? L10n.text("Loading photo preview") : L10n.text("Double-click to fit"))
    }

    private var isLoading: Bool {
        guard store.zoomMode != .actual else { return false }
        return store.currentPhotoRepresentation == .loadingPreview
            || store.currentPhotoRepresentation == .loadingRAW
    }
}

/// Observe double-clicks before NSSlider starts its synchronous tracking loop.
/// Ordinary clicks and drags pass through immediately to the native controls.
private struct ZoomFitDoubleClickSurface: NSViewRepresentable {
    let fit: () -> Void
    /// Off while the window is disabled, such as under a progress lock.
    @Environment(\.isEnabled) private var isEnabled

    func makeNSView(context: Context) -> MonitorView {
        let view = MonitorView()
        view.fit = fit
        view.isEnabled = isEnabled
        view.setAccessibilityElement(false)
        return view
    }

    func updateNSView(_ nsView: MonitorView, context: Context) {
        nsView.fit = fit
        nsView.isEnabled = isEnabled
    }

    static func dismantleNSView(_ nsView: MonitorView, coordinator: Void) {
        nsView.removeMonitor()
    }

    final class MonitorView: NSView {
        var fit: () -> Void = {}
        var isEnabled = true
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            removeMonitor()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
                guard let self, self.isEnabled, event.clickCount == 2,
                      let window = self.window, event.window === window,
                      window.attachedSheet == nil, NSApp.modalWindow == nil,
                      !self.isHiddenOrHasHiddenAncestor else { return event }
                let point = self.convert(event.locationInWindow, from: nil)
                let capsule = NSBezierPath(roundedRect: self.bounds,
                                          xRadius: self.bounds.height / 2,
                                          yRadius: self.bounds.height / 2)
                guard self.visibleRect.contains(point), capsule.contains(point) else { return event }
                self.fit()
                return nil
            }
        }

        func removeMonitor() {
            guard let monitor else { return }
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }
}
