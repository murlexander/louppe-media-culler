import AppKit
import SwiftUI

/// Who owns the keyboard when a key arrives.
struct SessionKeyRoutingContext: Equatable {
    let sessionOwnsEvent: Bool
    let hasModalPresentation: Bool
    let focusedResponderOwnsText: Bool
    let focusedResponderOwnsNavigation: Bool
    let isVoiceOverEnabled: Bool
    let isKeyboardNavigationEnabled: Bool

    init(
        sessionOwnsEvent: Bool,
        hasModalPresentation: Bool,
        focusedResponderOwnsText: Bool = false,
        focusedResponderOwnsNavigation: Bool = false,
        isVoiceOverEnabled: Bool = false,
        isKeyboardNavigationEnabled: Bool = false
    ) {
        self.sessionOwnsEvent = sessionOwnsEvent
        self.hasModalPresentation = hasModalPresentation
        self.focusedResponderOwnsText = focusedResponderOwnsText
        self.focusedResponderOwnsNavigation =
            focusedResponderOwnsNavigation
        self.isVoiceOverEnabled = isVoiceOverEnabled
        self.isKeyboardNavigationEnabled = isKeyboardNavigationEnabled
    }

    var acceptsReviewShortcuts: Bool {
        sessionOwnsEvent
            && !hasModalPresentation
            && !focusedResponderOwnsText
    }

    var acceptsNavigationShortcuts: Bool {
        acceptsReviewShortcuts && !focusedResponderOwnsNavigation
    }

    static let blocked = SessionKeyRoutingContext(sessionOwnsEvent: false, hasModalPresentation: false)

    @MainActor
    init(
        eventWindow: NSWindow?,
        eventWindowNumber: Int,
        sessionWindow: NSWindow?,
        keyWindow: NSWindow?,
        modalWindow: NSWindow?,
        applicationIsActive: Bool = true
    ) {
        guard let sessionWindow else {
            self = .blocked
            return
        }

        let eventCarriesExactSessionWindow = eventWindow === sessionWindow
        let eventCarriesSessionWindowNumber =
            eventWindow == nil
                && eventWindowNumber != 0
                && eventWindowNumber == sessionWindow.windowNumber
        let eventBelongsToSession =
            eventCarriesExactSessionWindow
                || eventCarriesSessionWindowNumber
        // AppKit can briefly clear NSApp.keyWindow while the same window becomes key
        // again, and can omit NSEvent.window while keeping its number. Accept either
        // identity in that gap, but never while Louppe is inactive or another window is key.
        let sessionIsConfirmedKeyWindow =
            keyWindow === sessionWindow
                || (
                    keyWindow == nil
                        && applicationIsActive
                        && eventBelongsToSession
                )
        let firstResponder = sessionWindow.firstResponder
        // SwiftUI makes the window's whole content view first responder after activation.
        // It may hold selectable text far below, but none of that text has the focus.
        let focusedResponder: NSResponder? =
            (firstResponder as? NSView) === sessionWindow.contentView
                ? nil
                : firstResponder
        self.init(
            sessionOwnsEvent:
                eventBelongsToSession && sessionIsConfirmedKeyWindow,
            hasModalPresentation:
                modalWindow != nil || sessionWindow.attachedSheet != nil,
            focusedResponderOwnsText:
                Self.responderOwnsText(focusedResponder),
            focusedResponderOwnsNavigation:
                Self.responderOwnsNavigation(focusedResponder),
            isVoiceOverEnabled: NSWorkspace.shared.isVoiceOverEnabled,
            isKeyboardNavigationEnabled: NSApp.isFullKeyboardAccessEnabled
        )
    }

    @MainActor
    static func responderOwnsText(
        _ responder: NSResponder?
    ) -> Bool {
        if responder is NSTextView { return true }
        if let control = responder as? NSControl {
            if control.currentEditor() != nil { return true }
            if let field = control as? NSTextField {
                return field.isEditable || field.isSelectable
            }
        }
        guard let view = responder as? NSView else { return false }
        return viewContainsTextOwner(view)
    }

    @MainActor
    static func responderOwnsNavigation(
        _ responder: NSResponder?
    ) -> Bool {
        guard let responder else { return false }
        return !(responder is NSWindow)
    }

    /// SwiftUI's selectable `Text` makes a private proxy first responder, with the
    /// public `NSTextField` nested below it.
    @MainActor
    private static func viewContainsTextOwner(_ view: NSView) -> Bool {
        if let textView = view as? NSTextView,
           textView.isEditable || textView.isSelectable {
            return true
        }
        if let textField = view as? NSTextField,
           textField.isEditable || textField.isSelectable {
            return true
        }
        return view.subviews.contains(where: viewContainsTextOwner)
    }
}

#if LOUPPE_TEST_SEAMS
@MainActor
enum SessionKeyMonitorTestProbe {
    private(set) static var activeMonitorCount = 0
    private(set) static var keyWindowOverride: NSWindow?

    static func didInstall() {
        activeMonitorCount += 1
    }

    static func didRemove() {
        precondition(activeMonitorCount > 0)
        activeMonitorCount -= 1
    }

    static func overrideKeyWindow(with window: NSWindow?) {
        keyWindowOverride = window
    }
}
#endif

/// Owns the keyboard monitor for exactly as long as this view is in a window.
/// `onAppear` and `@State` can be replaced apart from each other, which leaves a
/// visible session without a monitor, or a monitor without its session.
struct SessionKeyEventMonitor: NSViewRepresentable {
    let route: (NSEvent, NSWindow) -> Bool

    func makeNSView(context: Context) -> MonitorView {
        let view = MonitorView()
        view.route = route
        return view
    }

    func updateNSView(_ nsView: MonitorView, context: Context) {
        nsView.route = route
        nsView.installIfNeeded()
    }

    static func dismantleNSView(
        _ nsView: MonitorView,
        coordinator: Void
    ) {
        nsView.removeMonitor()
    }

    /// No `deinit` needed: a monitor exists only while the view is in a window, and
    /// leaving the window always runs `viewDidMoveToWindow` first.
    final class MonitorView: NSView {
        var route: (NSEvent, NSWindow) -> Bool = { _, _ in false }
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil {
                removeMonitor()
            } else {
                installIfNeeded()
            }
        }

        func installIfNeeded() {
            guard window != nil, monitor == nil else { return }
            guard let monitor = NSEvent.addLocalMonitorForEvents(
                matching: .keyDown,
                handler: { [weak self] event in
                    guard let self, let window = self.window else {
                        return event
                    }
                    return self.route(event, window) ? nil : event
                }
            ) else { return }
            self.monitor = monitor
#if LOUPPE_TEST_SEAMS
            SessionKeyMonitorTestProbe.didInstall()
#endif
        }

        func removeMonitor() {
            guard let monitor else { return }
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
#if LOUPPE_TEST_SEAMS
            SessionKeyMonitorTestProbe.didRemove()
#endif
        }

    }
}
