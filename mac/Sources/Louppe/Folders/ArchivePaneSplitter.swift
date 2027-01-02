import AppKit
import SwiftUI

/// Lays the folder splitter over the pane's trailing edge. It sits above the
/// whole row, so neither the outline nor the media view below takes its clicks.
struct ArchivePaneResizeOverlay: View {
    @ObservedObject var store: SessionStore

    var body: some View {
        HStack(spacing: 0) {
            Color.clear
                .frame(width: max(0, store.archiveFolderPaneWidth - 3))
                .allowsHitTesting(false)
            ArchivePaneSplitter(store: store)
                .frame(width: 7)
            Spacer(minLength: 0)
                .allowsHitTesting(false)
        }
    }
}

/// Dragged, or adjusted by VoiceOver as a splitter; a double-click restores the
/// standard width.
struct ArchivePaneSplitter: NSViewRepresentable {
    @ObservedObject var store: SessionStore
    @Environment(\.layoutDirection) private var layoutDirection

    func makeNSView(context: Context) -> SplitterView {
        let view = SplitterView()
        update(view)
        return view
    }

    func updateNSView(_ view: SplitterView, context: Context) { update(view) }

    private func update(_ view: SplitterView) {
        view.isRightToLeft = layoutDirection == .rightToLeft
        view.width = { [weak store] in store?.archiveFolderPaneWidth ?? ArchiveFolderPaneWidth.standard }
        view.setWidth = { [weak store] in store?.archiveFolderPaneWidth = ArchiveFolderPaneWidth.clamped($0.rounded()) }
        view.commit = { [weak store] in store?.commitArchiveFolderPaneWidth() }
    }

    @MainActor
    final class SplitterView: NSView {
        var isRightToLeft = false
        var width: () -> CGFloat = { ArchiveFolderPaneWidth.standard }
        var setWidth: (CGFloat) -> Void = { _ in }
        var commit: () -> Void = {}
        private var dragStart: (x: CGFloat, width: CGFloat)?

        override func resetCursorRects() {
            if #available(macOS 15.0, *) {
                addCursorRect(bounds, cursor: .columnResize)
            } else {
                addCursorRect(bounds, cursor: .resizeLeftRight)
            }
        }

        override func setFrameSize(_ newSize: NSSize) {
            super.setFrameSize(newSize)
            window?.invalidateCursorRects(for: self)
        }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override var mouseDownCanMoveWindow: Bool { false }

        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 {
                dragStart = nil
                setWidth(ArchiveFolderPaneWidth.standard)
                commit()
                return
            }
            dragStart = (event.locationInWindow.x, width())
        }

        override func mouseDragged(with event: NSEvent) {
            guard let start = dragStart else { return }
            let delta = (event.locationInWindow.x - start.x) * (isRightToLeft ? -1 : 1)
            setWidth(ArchiveFolderPaneWidth.clamped(start.width + delta))
        }

        override func mouseUp(with event: NSEvent) {
            guard dragStart != nil else { return }
            dragStart = nil
            commit()
        }

        override func isAccessibilityElement() -> Bool { true }
        override func accessibilityRole() -> NSAccessibility.Role? { .splitter }
        override func accessibilityLabel() -> String? { L10n.text("Folders width") }
        override func accessibilityValue() -> Any? { NSNumber(value: Double(width())) }
        override func accessibilityPerformIncrement() -> Bool { step(by: 20) }
        override func accessibilityPerformDecrement() -> Bool { step(by: -20) }

        private func step(by amount: CGFloat) -> Bool {
            setWidth(ArchiveFolderPaneWidth.clamped(width() + amount))
            commit()
            return true
        }
    }
}
