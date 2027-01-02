import Carbon
import SwiftUI

enum ReviewKeyboardLayer: String, CaseIterable, Hashable {
    case base, shift, command, commandShift

    var modifiers: CommandShortcutModifiers? {
        switch self {
        case .base: nil
        case .shift: .shift
        case .command: .command
        case .commandShift: .commandShift
        }
    }
    var command: Bool { self == .command || self == .commandShift }
    var shift: Bool { self == .shift || self == .commandShift }
    var prefix: String { modifiers?.display ?? "" }
    init(command: Bool, shift: Bool) {
        self = command ? (shift ? .commandShift : .command) : (shift ? .shift : .base)
    }
}

struct ReviewKeyboardLayerState {
    var latched = ReviewKeyboardLayer.base
    var held = ReviewKeyboardLayer.base
    var displayed: ReviewKeyboardLayer {
        .init(command: latched.command || held.command, shift: latched.shift || held.shift)
    }

    mutating func toggleCommand() { latched = .init(command: !latched.command, shift: latched.shift) }
    mutating func toggleShift() { latched = .init(command: latched.command, shift: !latched.shift) }
}

/// What the row under the map says about the chosen key on the displayed layer.
/// Used keys are explained by the filtered editor; free keys list assignable actions.
enum ReviewKeyStatus: Equatable {
    case used
    case unused
    case reserved
    case shiftedLetter
    case review(ReviewShortcutBinding, [ReviewShortcutAction])
    case command(CommandShortcutBinding, [CommandShortcutAction])
}

/// A visual index into the shortcut editor. Selecting a key never changes a binding.
struct ReviewKeyboardMap {
    let interpretation: ReviewShortcutInterpretation
    let layoutCharacters: [UInt16: String]
    var layer: ReviewKeyboardLayer = .base
    var modifiedCharacters: [UInt16: String] = [:]
    var modifiedCharactersByLayer: [ReviewKeyboardLayer: [UInt16: String]] = [:]

    static let rows: [[UInt16]] = [
        [50, 18, 19, 20, 21, 23, 22, 26, 28, 25, 29, 27, 24],
        [48, 12, 13, 14, 15, 17, 16, 32, 34, 31, 35, 33, 30, 42],
        [0, 1, 2, 3, 5, 4, 38, 40, 37, 41, 39],
        [6, 7, 8, 9, 11, 45, 46, 43, 47, 44],
    ]
    static let keyCodes: [UInt16] = rows.flatMap { $0 } + [51, 49, 123, 126, 125, 124]

    func character(for keyCode: UInt16) -> String? {
        if let special = ReviewShortcutBinding.specialLabels[keyCode] { return special }
        if keyCode == 51 { return "⌫" }
        if layer != .base { return modifiedCharacters[keyCode] }
        return interpretation == .physicalPosition
            ? ReviewShortcutBinding.positionLabels[keyCode] : layoutCharacters[keyCode]
    }

    func label(for keyCode: UInt16) -> String {
        switch keyCode {
        case 48: return "⇥"
        case 49: return L10n.text("Space")
        default: return character(for: keyCode)?.uppercased() ?? "–"
        }
    }

    func actions(for keyCode: UInt16, preferences: ReviewShortcutPreferences) -> [ReviewShortcutAction] {
        guard layer == .base || layer == .shift else { return [] }
        return ReviewShortcutAction.allCases.filter { action in
            preferences.assignments(for: action).contains { assignment in
                if layer == .shift {
                    // Match the router's Shift allowance: review letters keep
                    // working, but arrows/Space/Tab and punctuation do not.
                    let meaning = interpretation == .physicalPosition
                        ? ReviewShortcutBinding.positionLabels[assignment.binding.keyCode, default: ""]
                        : assignment.binding.character
                    guard !assignment.binding.isSpecial, !meaning.isEmpty,
                          meaning.unicodeScalars.allSatisfy({ CharacterSet.letters.contains($0) }) else { return false }
                }
                if interpretation == .physicalPosition || assignment.binding.isSpecial {
                    return assignment.binding.keyCode == keyCode
                }
                return assignment.binding.character == character(for: keyCode)?.lowercased()
            }
        }
    }

    func commandActions(for keyCode: UInt16, preferences: CommandShortcutPreferences) -> [CommandShortcutAction] {
        let matches = commandBindings(for: keyCode, preferences: preferences)
        return CommandShortcutAction.allCases.filter { action in matches.contains { $0.action == action } }
    }

    /// The base keyboard is an overview of every used key. Modifier layers
    /// narrow that overview using their actual input-source translations.
    func commandBindings(for keyCode: UInt16, preferences: CommandShortcutPreferences)
        -> [(action: CommandShortcutAction, binding: CommandShortcutBinding)] {
        CommandShortcutAction.allCases.flatMap { action in
            preferences.bindings(for: action).compactMap { binding in
                guard layer == .base || binding.modifiers == layer.modifiers else { return nil }
                if ReviewShortcutBinding.specialLabels[keyCode] != nil || keyCode == 51 {
                    return binding.keyCode == keyCode ? (action, binding) : nil
                }
                let bindingLayer = ReviewKeyboardLayer(command: binding.modifiers != .shift,
                                                       shift: binding.modifiers != .command)
                let characters = layer == .base ? modifiedCharactersByLayer[bindingLayer] ?? [:] : modifiedCharacters
                return binding.character == characters[keyCode] ? (action, binding) : nil
            }
        }
    }

    /// Offers only actions the editors would accept for this exact key, with
    /// each action's default view and media context.
    func status(for keyCode: UInt16, preferences: ReviewShortcutPreferences,
                commandPreferences: CommandShortcutPreferences) -> ReviewKeyStatus {
        let used = !actions(for: keyCode, preferences: preferences).isEmpty
            || !commandBindings(for: keyCode, preferences: commandPreferences).isEmpty
        switch layer {
        case .shift:
            // The router lets Shift-letter run the letter's review action; layout
            // mode compares the shifted character, so check what Shift produces.
            let meaning = interpretation == .physicalPosition
                ? ReviewShortcutBinding.positionLabels[keyCode] : modifiedCharacters[keyCode]?.lowercased()
            if let meaning, ReviewShortcutBinding.specialLabels[keyCode] == nil,
               meaning.unicodeScalars.allSatisfy({ CharacterSet.letters.contains($0) }) { return .shiftedLetter }
            return used ? .used : .unused
        case .base:
            guard !used else { return .used }
            let character = ReviewShortcutBinding.specialLabels[keyCode] ?? layoutCharacters[keyCode]
                ?? (interpretation == .physicalPosition ? ReviewShortcutBinding.positionLabels[keyCode] : nil)
            guard let character else { return .unused }
            let binding = ReviewShortcutBinding(character: character, keyCode: keyCode)
            let choices = ReviewShortcutAction.allCases.filter { action in
                var proposal = preferences
                return proposal.add(binding, for: action, scope: action.defaultScope)
            }
            return choices.isEmpty ? .unused : .review(binding, choices)
        case .command, .commandShift:
            guard !used else { return .used }
            guard let modifiers = layer.modifiers, let character = character(for: keyCode) else { return .unused }
            let binding = CommandShortcutBinding(character: character, keyCode: keyCode, modifiers: modifiers)
            if CommandShortcutPreferences.isReserved(binding) { return .reserved }
            let choices = CommandShortcutAction.allCases.filter {
                $0.isEditable && commandPreferences.conflict(for: binding, action: $0) == nil
            }
            return choices.isEmpty ? .unused : .command(binding, choices)
        }
    }

    /// Keys a shortcut editor row uses on the displayed layer, for hover previews.
    func keys(for action: ReviewShortcutAction?, command: CommandShortcutAction?,
              preferences: ReviewShortcutPreferences, commandPreferences: CommandShortcutPreferences) -> Set<UInt16> {
        Set(Self.keyCodes.filter { code in
            (action.map { actions(for: code, preferences: preferences).contains($0) } ?? false)
                || (command.map { commandActions(for: code, preferences: commandPreferences).contains($0) } ?? false)
        })
    }

    @MainActor
    static func currentLayoutCharacters(layer: ReviewKeyboardLayer = .base) -> [UInt16: String] {
        guard let inputSource = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let property = TISGetInputSourceProperty(inputSource, kTISPropertyUnicodeKeyLayoutData) else { return [:] }
        let data = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue()
        guard let bytes = CFDataGetBytePtr(data) else { return [:] }
        let layout = UnsafeRawPointer(bytes).assumingMemoryBound(to: UCKeyboardLayout.self)
        return withExtendedLifetime(data) {
            var result: [UInt16: String] = [:]
            for keyCode in ReviewShortcutBinding.positionLabels.keys {
                var deadKeyState: UInt32 = 0
                var length = 0
                var characters = [UniChar](repeating: 0, count: 8)
                let carbonModifiers = (layer.command ? UInt32(cmdKey) : 0) | (layer.shift ? UInt32(shiftKey) : 0)
                let status = UCKeyTranslate(layout, keyCode, UInt16(kUCKeyActionDown), carbonModifiers >> 8,
                                            UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysMask),
                                            &deadKeyState, characters.count, &length, &characters)
                guard status == noErr, length > 0 else { continue }
                let character = String(utf16CodeUnits: characters, count: length).lowercased()
                let binding = ReviewShortcutBinding(character: character, keyCode: keyCode)
                if binding.isValid { result[keyCode] = character }
            }
            return result
        }
    }
}
