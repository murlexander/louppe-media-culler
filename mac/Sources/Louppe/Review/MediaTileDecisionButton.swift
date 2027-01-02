import AppKit
import SwiftUI

/// Grid's decision target: a button that draws nothing. The tile can take
/// another photo during a press, or while the button has the keyboard, and that
/// ends both. An `NSButton` tracks a press in a loop of its own, which nothing
/// can end.
final class MediaTileDecisionButton: NSView {
    private let action: () -> Void
    private var isPressed = false
    private let touchActions = DirectTouchClickActions()
    var isEnabled = true
    var photoID: String? {
        didSet {
            guard photoID != oldValue else { return }
            isPressed = false
            if window?.firstResponder === self { window?.makeFirstResponder(nil) }
        }
    }

    init(action: @escaping () -> Void) {
        self.action = action
        super.init(frame: .zero)
        toolTip = L10n.text("Change Yes/No decision")
        touchActions.singleTap = { [weak self] _, _ in self?.press() }
        touchActions.install(on: self, includesSingleTap: true, includesDoubleTap: false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func press() { if isEnabled { action() } }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { isPressed = isEnabled }
    override func mouseDragged(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if isPressed, bounds.contains(convert(event.locationInWindow, from: nil)) { press() }
        isPressed = false
    }

    // The keyboard reaches it with Full Keyboard Access; a click leaves the
    // keyboard where it is.
    override var acceptsFirstResponder: Bool {
        isEnabled && NSApp.isFullKeyboardAccessEnabled && NSApp.currentEvent?.type != .leftMouseDown
    }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { bounds.fill() }
    override func keyDown(with event: NSEvent) {
        if event.charactersIgnoringModifiers == " " { press() } else { super.keyDown(with: event) }
    }

    override func menu(for event: NSEvent) -> NSMenu? { superview?.menu(for: event) }
    override func accessibilityHitTest(_ point: NSPoint) -> Any? { superview?.accessibilityHitTest(point) }
    override var accessibilityFocusedUIElement: Any? { (superview as? MediaTileView)?.decisionElement }
}
