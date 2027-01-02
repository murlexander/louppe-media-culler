import AppKit
import SwiftUI

/// Commits a click on the first mouse-up, without waiting for AppKit's
/// double-click interval; the second one opens the item selected by then.
class TileClickView: NSView {
    var onSingleClick: (NSEvent.ModifierFlags) -> Void
    var onDoubleClick: (() -> Void)?
    var dragPlan: (@MainActor (CGPoint, CGRect) -> OriginalFileDragArm.Resolver?)?
    var photoID: String? { didSet { if photoID != oldValue { cancelPress() } } }
    let dragArm = OriginalFileDragArm()
    private var mouseDownLocation: CGPoint?
    private var exceededDragThreshold = false
    private let touchActions = DirectTouchClickActions()

    // Top-left coordinates match the Grid document and GridPointerOrigin.
    override var isFlipped: Bool { true }

    init(
        onSingleClick: @escaping (NSEvent.ModifierFlags) -> Void,
        onDoubleClick: (() -> Void)?
    ) {
        self.onSingleClick = onSingleClick
        self.onDoubleClick = onDoubleClick
        super.init(frame: .zero)
        touchActions.singleTap = { [weak self] in
            guard let self, self.takes($0) else { return }
            self.window?.makeFirstResponder(nil)
            self.onSingleClick($1)
        }
        touchActions.doubleTap = { [weak self] in
            if let self, self.takes($0) { self.onDoubleClick?() }
        }
        touchActions.install(on: self, includesSingleTap: true,
                             includesDoubleTap: onDoubleClick != nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// A touch also reaches the recognizers of views around the one it hit.
    private func takes(_ point: CGPoint) -> Bool { hitTest(convert(point, to: superview)) === self }

    private func cancelPress() {
        mouseDownLocation = nil
        exceededDragThreshold = false
        dragArm.disarm()
        for recognizer in gestureRecognizers where recognizer.isEnabled {
            recognizer.isEnabled = false
            recognizer.isEnabled = true
        }
    }

    override var acceptsFirstResponder: Bool { false }

    /// An inactive window stays put while a drag starts here; a plain
    /// click still activates and orders it front on mouse-up, as in Finder.
    override func shouldDelayWindowOrdering(for event: NSEvent) -> Bool { dragPlan != nil }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func mouseDown(with event: NSEvent) {
        // A photo click returns keyboard navigation to the session instead
        // of leaving Space/arrows owned by the last toolbar control.
        window?.makeFirstResponder(nil)
        let point = convert(event.locationInWindow, from: nil)
        mouseDownLocation = point
        exceededDragThreshold = false
        dragArm.arm(event: event, at: point,
                    resolve: event.clickCount == 1 ? dragPlan?(point, bounds) : nil)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = mouseDownLocation else { return }
        let current = convert(event.locationInWindow, from: nil)
        let dx = current.x - start.x
        let dy = current.y - start.y
        if dx * dx + dy * dy >= OriginalFileDragArm.thresholdSquared {
            exceededDragThreshold = true
        }
        dragArm.dragged(event, to: current, in: self)
    }

    override func mouseUp(with event: NSEvent) {
        defer {
            mouseDownLocation = nil
            exceededDragThreshold = false
            dragArm.mouseUp()
        }
        guard let start = mouseDownLocation else { return }
        let end = convert(event.locationInWindow, from: nil)
        let dx = end.x - start.x
        let dy = end.y - start.y
        guard !exceededDragThreshold,
              dx * dx + dy * dy < OriginalFileDragArm.thresholdSquared else {
            return
        }
        if event.clickCount >= 2, let onDoubleClick {
            onDoubleClick()
        } else {
            onSingleClick(event.modifierFlags)
        }
    }
}
