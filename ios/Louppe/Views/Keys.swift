import SwiftUI
import UIKit

/// One keyboard command. A held Command key lists them by title, and the menu bar finds them by it.
struct Key {
    let title: String
    let input: String
    var modifiers: UIKeyModifierFlags = []
    /// Whether a key that is held down does it again and again.
    var repeats = true
    /// Whether it does something now, and whether what it switches is on. The menu bar shows both.
    var isOn = true
    var isChosen = false
    let action: () -> Void

    init(_ title: String, _ input: String, _ modifiers: UIKeyModifierFlags = [], repeats: Bool = true, isOn: Bool = true, isChosen: Bool = false, action: @escaping () -> Void) {
        (self.title, self.input, self.modifiers, self.repeats, self.isOn, self.isChosen, self.action) = (title, input, modifiers, repeats, isOn, isChosen, action)
    }
}

/// Keyboard commands for one screen. Hidden SwiftUI buttons would do the same, but VoiceOver finds them.
struct KeyCommands: UIViewRepresentable {
    let isEnabled: Bool
    /// Off on a page that the system's own focus goes through: Tab, the arrows and Return would do nothing there while
    /// a view of ours has the keys. Its commands come from the menu bar, so each needs Command.
    var takesKeys = true
    let keys: [Key]

    func makeUIView(context: Context) -> KeyView {
        let view = KeyView()
        view.takesKeys = takesKeys
        return view
    }

    func updateUIView(_ view: KeyView, context: Context) {
        view.keys = keys
        view.isEnabled = isEnabled
        view.tellMenu()
    }

    static func dismantleUIView(_ view: KeyView, coordinator: ()) { MenuBar.shared.leave(view) }
}

final class KeyView: UIView {
    var keys: [Key] = []
    var takesKeys = true
    private var telling: Task<Void, Never>?
    var isEnabled = false {
        didSet { if isEnabled != oldValue { listen() } }
    }

    override var canBecomeFirstResponder: Bool { isEnabled && takesKeys }
    /// It listens to a real keyboard only. Without this, opening a menu brings up the one on screen.
    override var inputView: UIView? { UIView(frame: .zero) }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        listen()
    }

    private func listen() {
        // After the current update, so that a closing sheet or viewer has let go first.
        DispatchQueue.main.async { [self] in
            if isEnabled, window != nil {
                if takesKeys { becomeFirstResponder() }
                MenuBar.shared.show(self)
            } else {
                if isFirstResponder { resignFirstResponder() }
                MenuBar.shared.leave(self)
            }
        }
    }

    /// Once the screen has been still for a moment, so that the menus cost nothing while photos go by.
    func tellMenu() {
        telling?.cancel()
        telling = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            if let self, !Task.isCancelled, isEnabled, window != nil, MenuBar.shared.isFront(self) { MenuBar.shared.show(self) }
        }
    }

    /// From the menu bar.
    func run(_ title: String) {
        if !isCovered, let key = keys.first(where: { $0.title == title }), key.isOn { key.action() }
    }

    /// Undo in the Edit menu, which text fields answer for themselves.
    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        action == #selector(undo) ? !isCovered && keys.contains { $0.title == "Undo" && $0.isOn } : super.canPerformAction(action, withSender: sender)
    }

    @objc private func undo(_ sender: Any?) { run("Undo") }

    /// A menu, a question or iOS's own picker lies over the screen, and the keys are its own.
    private var isCovered: Bool {
        var next: UIResponder? = self
        while let one = next, !(one is UIViewController) { next = one.next }
        guard let above = (next as? UIViewController)?.presentedViewController else { return false }
        // The panel of the grid lets touches through, and the keys with them.
        return !above.isBeingDismissed && above.popoverPresentationController?.passthroughViews?.isEmpty != false
    }

    override var keyCommands: [UIKeyCommand]? {
        isCovered ? nil : keys.enumerated().map { index, key in
            let command = UIKeyCommand(title: key.title, action: #selector(pressed), input: key.input, modifierFlags: key.modifiers, propertyList: index)
            command.wantsPriorityOverSystemBehavior = true
            if !key.repeats { command.repeatBehavior = .nonRepeatable }
            return command
        }
    }

    @objc private func pressed(_ command: UIKeyCommand) {
        guard let index = command.propertyList as? Int, keys.indices.contains(index), keys[index].isOn else { return }
        keys[index].action()
    }
}
