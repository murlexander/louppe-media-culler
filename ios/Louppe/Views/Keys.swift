import SwiftUI
import UIKit

/// One keyboard command. A held Command key lists them by title.
struct Key {
    let title: String
    let input: String
    var modifiers: UIKeyModifierFlags = []
    /// Whether a key that is held down does it again and again.
    var repeats = true
    let action: () -> Void

    init(_ title: String, _ input: String, _ modifiers: UIKeyModifierFlags = [], repeats: Bool = true, action: @escaping () -> Void) {
        (self.title, self.input, self.modifiers, self.repeats, self.action) = (title, input, modifiers, repeats, action)
    }
}

/// Keyboard commands for one screen. Hidden SwiftUI buttons would do the same, but VoiceOver finds them.
struct KeyCommands: UIViewRepresentable {
    let isEnabled: Bool
    let keys: [Key]

    func makeUIView(context: Context) -> KeyView { KeyView() }

    func updateUIView(_ view: KeyView, context: Context) {
        view.keys = keys
        view.isEnabled = isEnabled
    }
}

final class KeyView: UIView {
    var keys: [Key] = []
    var isEnabled = false {
        didSet { if isEnabled != oldValue { listen() } }
    }

    override var canBecomeFirstResponder: Bool { isEnabled }
    /// It listens to a real keyboard only. Without this, opening a menu brings up the one on screen.
    override var inputView: UIView? { UIView(frame: .zero) }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        listen()
    }

    private func listen() {
        // After the current update, so that a closing sheet or viewer has let go first.
        DispatchQueue.main.async { [self] in
            if isEnabled, window != nil { becomeFirstResponder() } else if isFirstResponder { resignFirstResponder() }
        }
    }

    /// A menu, a question or iOS's own picker lies over the screen, and the keys are its own.
    private var isCovered: Bool {
        var next: UIResponder? = self
        while let one = next, !(one is UIViewController) { next = one.next }
        guard let above = (next as? UIViewController)?.presentedViewController else { return false }
        return !above.isBeingDismissed
    }

    override var keyCommands: [UIKeyCommand]? {
        isCovered ? nil : keys.enumerated().map { index, key in
            let command = UIKeyCommand(title: key.title, action: #selector(run), input: key.input, modifierFlags: key.modifiers, propertyList: index)
            command.wantsPriorityOverSystemBehavior = true
            if !key.repeats { command.repeatBehavior = .nonRepeatable }
            return command
        }
    }

    @objc private func run(_ command: UIKeyCommand) {
        guard let index = command.propertyList as? Int, keys.indices.contains(index) else { return }
        keys[index].action()
    }
}
