import AppKit
import SwiftUI

/// Whether the host window currently has no attached sheet. A sheet that is
/// still attached (opening or closing) owns VoiceOver focus and covers the
/// window, so status panels show, start their timer and are spoken only
/// once this is true. A closed window counts as busy until its host is
/// presented again.
@MainActor
final class WindowSheetState: ObservableObject {
    @Published fileprivate(set) var isSheetFree = false

    #if LOUPPE_TEST_SEAMS
    /// Offscreen host tests set the window's sheet state directly.
    func setSheetFreeForTesting(_ isSheetFree: Bool) { self.isSheetFree = isSheetFree }
    #endif
}

/// Feeds `WindowSheetState` from its window's sheet and close notifications.
struct WindowSheetProbe: NSViewRepresentable {
    let state: WindowSheetState

    func makeNSView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.state = state
        return view
    }

    func updateNSView(_ view: ProbeView, context: Context) { view.state = state }

    static func dismantleNSView(_ view: ProbeView, coordinator: ()) { view.stopObserving() }

    final class ProbeView: NSView {
        weak var state: WindowSheetState?
        private var tokens: [NSObjectProtocol] = []
        private var windowIsClosed = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopObserving()
            // Presented (again): a previous close no longer applies.
            windowIsClosed = false
            guard let window else { return publish(false) }
            let center = NotificationCenter.default
            func observe(_ name: Notification.Name, _ handle: @escaping @MainActor (ProbeView) -> Void) {
                tokens.append(center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { if let self { handle(self) } }
                })
            }
            observe(NSWindow.willBeginSheetNotification) { $0.publish(false) }
            observe(NSWindow.didEndSheetNotification) { $0.refresh() }
            observe(NSWindow.willCloseNotification) { view in
                view.windowIsClosed = true
                view.publish(false)
            }
            observe(NSWindow.didBecomeMainNotification) { view in
                view.windowIsClosed = false
                view.refresh()
            }
            refresh()
        }

        func stopObserving() {
            tokens.forEach(NotificationCenter.default.removeObserver)
            tokens = []
        }

        private func refresh() {
            publish(window != nil && !windowIsClosed && window?.attachedSheet == nil)
        }

        private func publish(_ isSheetFree: Bool) {
            guard let state, state.isSheetFree != isSheetFree else { return }
            state.isSheetFree = isSheetFree
        }
    }
}

/// Hosts the session's status notices: the window probe, and speaking each
/// notice once its window has no sheet. Pair with `StatusNoticeLayer`.
struct StatusNoticeHosting: ViewModifier {
    @ObservedObject var store: SessionStore
    @ObservedObject var sheetState: WindowSheetState

    private struct Trigger: Equatable {
        let noticeID: UUID?
        let isSheetFree: Bool
    }

    func body(content: Content) -> some View {
        content
            .background(WindowSheetProbe(state: sheetState))
            .onChange(of: Trigger(noticeID: store.statusNotice?.id, isSheetFree: sheetState.isSheetFree),
                      initial: true) { _, trigger in
                if trigger.noticeID != nil, trigger.isSheetFree { store.announceStatusNoticeIfNeeded() }
            }
    }
}

/// The session's status panel, shown once its window has no sheet, so an
/// Export panel's 6 seconds start only when it can be seen.
struct StatusNoticeLayer: View {
    @ObservedObject var store: SessionStore
    @ObservedObject var sheetState: WindowSheetState

    var body: some View {
        ZStack {
            if let notice = store.statusNotice, sheetState.isSheetFree {
                panel(notice)
                    .id(notice.id)
                    // A fade only, with or without Reduce Motion.
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.2), value: store.statusNotice?.id)
        .animation(.easeOut(duration: 0.2), value: sheetState.isSheetFree)
    }

    @ViewBuilder
    private func panel(_ notice: SessionStatusNotice) -> some View {
        switch notice {
        case .export(let export):
            SessionStatusPanel(
                title: export.title,
                detail: export.detail,
                action: .init(title: export.revealTitle) { store.revealExportCompletion() },
                closesAfter: store.exportCompletionVisibleDuration,
                dismiss: { store.dismissStatusNotice() }
            )
        case .countReport(let report):
            SessionStatusPanel(
                title: report.title,
                detail: report.detail,
                closesAfter: store.exportCompletionVisibleDuration,
                dismiss: { store.dismissStatusNotice() }
            )
        case .sourceOperation(let source):
            let isRefreshing: Bool = { if case .scanning = store.phase { return true }; return false }()
            SessionStatusPanel(
                title: source.title,
                detail: source.detail,
                // The ⌘Z reminder only while Undo is available, as spoken.
                lines: store.isNextUndo(of: source) ? source.reminder.map { [$0] } ?? [] : [],
                activity: isRefreshing ? L10n.text("Refreshing the session…") : nil,
                action: SessionStatusPanel.undoAction(for: source, isNextUndo: store.isNextUndo(of: source),
                                                      canUndo: store.canUndo) { store.undoSourceOperation(of: source) },
                closesAfter: nil,
                dismiss: { store.dismissStatusNotice() }
            )
        }
    }
}
