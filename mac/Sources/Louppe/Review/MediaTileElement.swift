import AppKit

/// One of the things VoiceOver finds in a tile. It belongs to one photo: when
/// the tile lets that photo go, the element loses its tile and does nothing
/// more, however long a client keeps it.
@MainActor
final class MediaTileElement: NSAccessibilityElement {
    enum Part: CaseIterable { case media, decision, cues }
    let part: Part
    weak var tile: MediaTileView?
    private var lastValue: String?

    init(_ part: Part, of tile: MediaTileView) {
        self.part = part
        self.tile = tile
        super.init()
        lastValue = value
    }

    var isShown: Bool {
        switch part {
        case .media: true
        case .decision: tile?.hasDecisionButton == true
        case .cues: tile?.hasDecisionButton == true && tile?.cues.isEmpty == false
        }
    }

    func noteChange() {
        guard value != lastValue else { return }
        lastValue = value
        NSAccessibility.post(element: self, notification: .valueChanged)
    }

    private var state: MediaTileState? { tile?.state }
    private var value: String? {
        guard let state else { return nil }
        return switch part {
        case .media: MediaTileAccessibility.value(for: state.item, marks: state.marks, areMarksKnown: state.areMarksKnown,
                                                   isCurrent: state.isCurrent, isSelected: state.isSelected)
        case .decision: MediaTileAccessibility.decisionDescription(for: state.marks.decision)
        case .cues: tile?.cues.map { "\($0.title): \($0.compactValue)" }.joined(separator: ", ")
        }
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { part == .cues ? .image : .button }
    override func accessibilityRoleDescription() -> String? { accessibilityRole()?.description(with: nil) }
    override func accessibilityLabel() -> String? {
        guard let name = state?.item.displayName else { return nil }
        return switch part {
        case .media: name
        case .decision: L10n.text("Change decision for \(name)")
        case .cues: L10n.text("Quality cues for \(name)")
        }
    }
    override func accessibilityValue() -> Any? { value }
    override func accessibilityHelp() -> String? {
        switch part {
        case .media: state.map { MediaTileAccessibility.actionHint(canRate: $0.canRate) }
        case .decision: L10n.text("Change Yes/No decision")
        case .cues: nil
        }
    }
    override func isAccessibilitySelected() -> Bool { part == .media && (state?.isCurrent == true || state?.isSelected == true) }
    override func isAccessibilityEnabled() -> Bool { tile?.isEnabled(part) == true }
    override func accessibilityParent() -> Any? { tile.flatMap { NSAccessibility.unignoredAncestor(of: $0) } }
    override func accessibilityFrame() -> NSRect {
        tile.map { NSAccessibility.screenRect(fromView: $0, rect: $0.frame(of: part)) } ?? .zero
    }
    override func accessibilityWindow() -> Any? { tile?.window }
    override func accessibilityTopLevelUIElement() -> Any? { tile?.window }
    override func isAccessibilityFocused() -> Bool { part == .decision && tile?.decisionHasFocus == true }
    override func setAccessibilityFocused(_ isFocused: Bool) { if part == .decision { tile?.focusDecision(isFocused) } }

    override func accessibilityPerformPress() -> Bool {
        guard part != .cues, isAccessibilityEnabled() else { return false }
        return tile?.press(part) == true
    }
    override func accessibilityPerformShowMenu() -> Bool { tile?.showMenu(at: tile?.frame(of: part)) == true }

    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        guard part == .media else { return nil }
        return tile?.namedActions().map { action in
            NSAccessibilityCustomAction(name: action.title) { MainActor.assumeIsolated { action.run() } }
        }
    }
}
