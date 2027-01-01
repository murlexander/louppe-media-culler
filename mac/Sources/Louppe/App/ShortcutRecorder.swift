import AppKit
import SwiftUI

protocol RecordableShortcut {
    /// Whether the key is recorded with Command. Without it, Command chords
    /// stay with the menus while recording.
    static var usesCommand: Bool { get }
    static func capture(_ event: NSEvent) -> Self?
}

extension ReviewShortcutBinding: RecordableShortcut { static var usesCommand: Bool { false } }
extension CommandShortcutBinding: RecordableShortcut { static var usesCommand: Bool { true } }

struct ShortcutRecorder<Shortcut: RecordableShortcut>: NSViewRepresentable {
    var title: String
    var actionTitle: String
    var automaticallyRecord = false
    /// Returns whether the shortcut was taken, which ends the recording.
    var onCapture: (Shortcut) -> Bool
    var onInvalid: () -> Void
    var onCancel: () -> Void = {}

    func makeNSView(context: Context) -> ShortcutRecorderButton {
        let button = ShortcutRecorderButton()
        button.usesCommand = Shortcut.usesCommand
        button.bezelStyle = .rounded
        button.setButtonType(.momentaryPushIn)
        button.target = button
        button.action = #selector(ShortcutRecorderButton.startRecording)
        updateNSView(button, context: context)
        return button
    }

    func updateNSView(_ button: ShortcutRecorderButton, context: Context) {
        button.shortcutTitle = title
        button.actionTitle = actionTitle
        button.onKey = { event in
            guard let shortcut = Shortcut.capture(event) else {
                onInvalid()
                return false
            }
            return onCapture(shortcut)
        }
        button.onCancel = onCancel
        button.automaticallyRecord = automaticallyRecord
        button.refreshTitle()
        button.startAutomaticallyIfNeeded()
    }
}

final class ShortcutRecorderButton: NSButton {
    var usesCommand = false
    var shortcutTitle = ""
    var actionTitle = ""
    var onKey: ((NSEvent) -> Bool)?
    var onCancel: (() -> Void)?
    var automaticallyRecord = false
    private var didAutomaticallyRecord = false
    private(set) var isRecording = false

    override var acceptsFirstResponder: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        startAutomaticallyIfNeeded()
    }

    func startAutomaticallyIfNeeded() {
        guard automaticallyRecord, !didAutomaticallyRecord, window != nil else { return }
        didAutomaticallyRecord = true
        startRecording()
    }

    @objc func startRecording() {
        isRecording = true
        window?.makeFirstResponder(self)
        refreshTitle()
    }

    func refreshTitle() {
        let prompt = usesCommand ? L10n.text("Press a shortcut…") : L10n.text("Press a key…")
        title = isRecording ? prompt : shortcutTitle
        setAccessibilityLabel(L10n.text("\(actionTitle): \(title)"))
        setAccessibilityHelp(L10n.text("Click to record a shortcut. Escape cancels."))
    }

    override func resignFirstResponder() -> Bool {
        cancelRecording()
        return super.resignFirstResponder()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard isRecording else { return super.performKeyEquivalent(with: event) }
        if preservesNativeOwnership(of: event) {
            cancelRecording()
            return false
        }
        record(event)
        return true
    }

    override func keyDown(with event: NSEvent) {
        guard isRecording else { return super.keyDown(with: event) }
        if preservesNativeOwnership(of: event) {
            cancelRecording()
            return super.keyDown(with: event)
        }
        record(event)
    }

    private func preservesNativeOwnership(of event: NSEvent) -> Bool {
        var modifiers = event.modifierFlags
        // Plain Tab moves the focus on instead of being an invalid Command shortcut.
        if usesCommand, event.keyCode == 48, !modifiers.contains(.command) { return true }
        // AppKit attaches these flags to ordinary arrows. Match the session
        // router's normalization while preserving real modified/native chords.
        if 123...126 ~= event.keyCode { modifiers.subtract([.numericPad, .function]) }
        var nativeModifiers: NSEvent.ModifierFlags = [.control, .option, .function, .help]
        if !usesCommand { nativeModifiers.insert(.command) }
        return !modifiers.isDisjoint(with: nativeModifiers)
            || (NSWorkspace.shared.isVoiceOverEnabled && modifiers.contains(.capsLock))
    }

    private func cancelRecording() {
        isRecording = false
        refreshTitle()
    }

    private func record(_ event: NSEvent) {
        guard !event.isARepeat else { return }
        if event.keyCode == 53 {
            cancelRecording()
            onCancel?()
        } else if onKey?(event) == true {
            cancelRecording()
        }
    }
}
