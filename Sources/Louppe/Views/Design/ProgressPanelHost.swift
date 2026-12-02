import AppKit
import SwiftUI

private struct CoveredByProgressPanelKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// True while the progress panel shows over this content. SwiftUI hides
    /// covered SwiftUI views itself; AppKit-hosted ones (the review
    /// collection, the inspector's own hosting view) read this.
    var isCoveredByProgressPanel: Bool {
        get { self[CoveredByProgressPanelKey.self] }
        set { self[CoveredByProgressPanelKey.self] = newValue }
    }
}

/// A running job's glass panel over the window (`SessionStore.progressFlow`),
/// in Clean Up's layout (`OperationProgressContent` in `FloatingStatusPanel`).
struct ProgressPanel: View {
    let state: ProgressPanelState
    /// The host's keyboard focus on the ✕, if it tracks one.
    var stopKeyboardFocus: FocusState<Bool>.Binding?

    var body: some View {
        FloatingStatusPanel {
            OperationProgressContent(headline: state.headline, progress: state.progress,
                                     accessibilityLabel: state.accessibilityLabel, stop: state.stop,
                                     stopKeyboardFocus: stopKeyboardFocus) {
                ForEach(state.statuses, id: \.self) { OperationProgressStatus($0) }
                ForEach(state.notes, id: \.self) { OperationProgressNote($0) }
            }
        }
    }
}

/// Hosts the progress panel in RootView, over everything but the recovery
/// overlay, and holds the window lock's keyboard side:
/// - The panel shows once per job (latched on its generation), after
///   `progressPanelMountDelay` and once the window has no sheet. A job that
///   ends sooner never shows, takes VoiceOver focus or announces.
/// - When it shows, VoiceOver moves to it; each step's headline is
///   announced once per job, never a count tick (`ProgressPanelState.step`).
/// - While the window is locked, every key aimed at the window is swallowed
///   except Command chords (whose menu items the lock disables) and Escape
///   when the panel's ✕ is showing and enabled, which runs it. With that ✕,
///   Tab moves keyboard focus to it and Space then presses it, so Full
///   Keyboard Access reaches it; nothing under the panel takes focus.
/// - It fades in and out (at once with Reduce Motion); nothing slides.
struct ProgressPanelLayer: View {
    @ObservedObject var store: SessionStore
    @ObservedObject var sheetState: WindowSheetState
    /// True while the panel shows; RootView hides the window's content from
    /// VoiceOver meanwhile, so the panel is all it reaches.
    @Binding var isShowing: Bool
    /// The album, Photos Open and Export workers publish their progress here.
    @ObservedObject private var albums: PhotosOrganizationReviewModel
    @ObservedObject private var photos: PhotosLibraryBrowser
    /// The handed-off Export flow's worker changes.
    @ObservedObject private var exports: ObservableRelay
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var delayedGeneration: UInt64?
    @State private var latchedGeneration: UInt64?
    /// Steps already spoken: each is heard once per job, even when a job
    /// returns to it (an album update alternates between steps per batch).
    @State private var announcedSteps: Set<AnnouncedStep> = []
    @AccessibilityFocusState private var isPanelFocused: Bool
    @FocusState private var isStopKeyboardFocused: Bool
    /// Tab put keyboard focus on this job's ✕; Space presses it then.
    @State private var stopTargetGeneration: UInt64?

    init(store: SessionStore, sheetState: WindowSheetState, isShowing: Binding<Bool>) {
        self.store = store
        self.sheetState = sheetState
        _isShowing = isShowing
        albums = store.photosOrganizationModel
        photos = store.photosBrowser
        exports = store.exportPanelRelay
    }

    private struct AnnouncedStep: Hashable {
        let generation: UInt64
        let step: String
    }

    private var generation: UInt64? {
        guard let flow = store.progressFlow, flow.showsPanel else { return nil }
        return flow.generation
    }

    /// Latched for this job: the panel stays while it runs, even if a sheet
    /// such as "Stop copying?" opens over the window.
    private var isMounted: Bool { generation != nil && latchedGeneration == generation }

    var body: some View {
        ZStack {
            if isMounted, let state = store.progressPanelState {
                ProgressPanel(state: state, stopKeyboardFocus: $isStopKeyboardFocused)
                    .accessibilityElement(children: .contain)
                    .accessibilityFocused($isPanelFocused)
                    .transition(.opacity)
                    // Once per mount, never on a progress tick: VoiceOver
                    // lands on Copy's enabled ✕, otherwise on the panel.
                    .onAppear { if state.stop?.focusesOnAppear != true { isPanelFocused = true } }
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: isMounted)
        .background {
            ProgressLockKeyMonitor { event in handleLockedKey(event) }
        }
        .task(id: generation) {
            // The job this task waits for; a newer one replaces the task.
            guard let waiting = generation else { return }
            do { try await Task.sleep(for: store.progressPanelMountDelay) } catch { return }
            guard !Task.isCancelled, generation == waiting else { return }
            delayedGeneration = waiting
            latchIfReady()
        }
        .onChange(of: isMounted, initial: true) { _, mounted in isShowing = mounted }
        .onChange(of: sheetState.isSheetFree) { _, _ in latchIfReady() }
        .onChange(of: AnnouncedStep(generation: latchedGeneration ?? 0, step: store.progressPanelState?.announcedStep ?? ""),
                  initial: false) { _, _ in announceIfNeeded() }
        .onChange(of: generation) { _, generation in
            if generation == nil {
                latchedGeneration = nil
                announcedSteps = []
            }
        }
    }

    private func latchIfReady() {
        guard let generation, delayedGeneration == generation, sheetState.isSheetFree,
              latchedGeneration != generation else { return }
        latchedGeneration = generation
        announceIfNeeded()
    }

    /// One announcement per semantic step: its headline, once per job and
    /// step, only while the panel shows.
    private func announceIfNeeded() {
        guard isMounted, let generation, let state = store.progressPanelState else { return }
        guard announcedSteps.insert(AnnouncedStep(generation: generation, step: state.announcedStep)).inserted
        else { return }
        store.announce(state.headline)
    }

    /// True swallows the event.
    private func handleLockedKey(_ event: NSEvent) -> Bool {
        guard store.isProgressFlowLocking else { return false }
        let commandChord = !event.modifierFlags.intersection([.command]).isEmpty
        if commandChord { return false }
        guard isMounted, let stop = store.progressPanelState?.stop, stop.isEnabled else { return true }
        switch event.keyCode {
        case 53 where stop.handlesEscape:
            return false
        case 48:
            // Tab or Shift-Tab: the ✕ is the only control that takes focus.
            stopTargetGeneration = generation
            isStopKeyboardFocused = true
            return true
        case 49 where stopTargetGeneration == generation:
            stop.action()
            return true
        default:
            return true
        }
    }
}

/// The lock's key monitor: sees key-downs aimed at its own window while that
/// window has no sheet and no modal session runs (a sheet or alert keeps its
/// own keys).
private struct ProgressLockKeyMonitor: NSViewRepresentable {
    let handle: (NSEvent) -> Bool

    func makeNSView(context: Context) -> MonitorView {
        let view = MonitorView()
        view.handle = handle
        return view
    }

    func updateNSView(_ view: MonitorView, context: Context) { view.handle = handle }

    static func dismantleNSView(_ view: MonitorView, coordinator: ()) { view.removeMonitor() }

    final class MonitorView: NSView {
        var handle: (NSEvent) -> Bool = { _ in false }
        private var monitor: Any?

        /// Keys only: clicks pass through to the window below.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            removeMonitor()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let window = self.window, event.window === window,
                      window.attachedSheet == nil, NSApp.modalWindow == nil else { return event }
                return self.handle(event) ? nil : event
            }
        }

        func removeMonitor() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }
}

/// "Stop copying?" for the panel's Copy: attached at Root, since the Export
/// sheet has closed. Only its Stop Copying sets the worker's cancel flag.
struct CopyStopConfirmation: View {
    @ObservedObject var store: SessionStore
    /// Fires when the handed-off Export flow's worker changes.
    @ObservedObject var relay: ObservableRelay

    var body: some View {
        let exporter = store.exportFlow?.exporter
        Color.clear
            .accessibilityHidden(true)
            .confirmationDialog(
                L10n.text("Stop copying?"),
                isPresented: Binding(
                    get: { exporter?.isCopyStopConfirmationPresented == true },
                    set: { if !$0 { exporter?.dismissCopyStopConfirmation() } }),
                titleVisibility: .visible
            ) {
                Button(L10n.text("Stop Copying")) { exporter?.confirmCopyStop() }
                Button(L10n.text("Keep Copying"), role: .cancel) { exporter?.dismissCopyStopConfirmation() }
            } message: {
                Text(L10n.text("Completed media stays at the destination. Only the file being copied rolls back."))
            }
    }
}
