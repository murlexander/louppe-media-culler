import Carbon
import SwiftUI

struct ReviewKeyboardView: View {
    private static let rowHeight: CGFloat = 27
    let map: ReviewKeyboardMap
    let preferences: ReviewShortcutPreferences
    var commandPreferences = CommandShortcutPreferences()
    var toggleCommand: () -> Void = {}
    var toggleShift: () -> Void = {}
    @Binding var selectedKey: UInt16?
    var focusedKey: FocusState<UInt16?>.Binding
    /// Keys of the editor row under the pointer; never a selection.
    var highlightedKeys: Set<UInt16> = []

    var body: some View {
        GeometryReader { geometry in
            // Compact ANSI Mac proportions: every row spans 14½ key pitches. The fixed
            // keys only complete the keyboard; they are no controls.
            let unit = max(0, (geometry.size.width - 13.5 * 3) / 14.5)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 3) {
                    fixedKey("esc", units: 1.5, unit: unit)
                    ForEach(Array(functionSymbols.enumerated()), id: \.offset) { index, symbol in
                        VStack(spacing: 1) {
                            Image(systemName: symbol).font(.system(size: 8))
                            Text("F\(index + 1)").font(.system(size: 6))
                        }
                        .foregroundStyle(.secondary)
                        .frame(width: unit, height: Self.rowHeight)
                        .overlay(keyOutline())
                        .accessibilityHidden(true)
                    }
                    fixedKey("⏻", units: 1, unit: unit)
                }
                HStack(spacing: 3) {
                    ForEach(ReviewKeyboardMap.rows[0], id: \.self) { code in
                        key(code).frame(width: unit)
                    }
                    key(51).frame(width: width(1.5, unit: unit))
                }
                HStack(spacing: 3) {
                    ForEach(ReviewKeyboardMap.rows[1], id: \.self) { code in
                        key(code).frame(width: width(code == 48 ? 1.5 : 1, unit: unit))
                    }
                }
                HStack(spacing: 3) {
                    fixedKey("⇪", units: 1.75, unit: unit)
                    ForEach(ReviewKeyboardMap.rows[2], id: \.self) { code in
                        key(code).frame(width: unit)
                    }
                    fixedKey("↩", units: 1.75, unit: unit)
                }
                HStack(spacing: 3) {
                    modifierKey("⇧", title: L10n.text("Shift"), active: map.layer.shift, action: toggleShift)
                        .frame(width: width(2.25, unit: unit))
                    ForEach(ReviewKeyboardMap.rows[3], id: \.self) { code in
                        key(code).frame(width: unit)
                    }
                    modifierKey("⇧", title: L10n.text("Shift"), active: map.layer.shift, action: toggleShift)
                        .frame(width: width(2.25, unit: unit))
                }
                HStack(spacing: 3) {
                    Image(systemName: "globe")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .frame(width: unit, height: Self.rowHeight)
                        .overlay(keyOutline())
                        .accessibilityHidden(true)
                    fixedKey("⌃", units: 1, unit: unit)
                    fixedKey("⌥", units: 1, unit: unit)
                    modifierKey("⌘", title: L10n.text("Command"), active: map.layer.command, action: toggleCommand)
                        .frame(width: width(1.25, unit: unit))
                    key(49).frame(width: width(5, unit: unit))
                    modifierKey("⌘", title: L10n.text("Command"), active: map.layer.command, action: toggleCommand)
                        .frame(width: width(1.25, unit: unit))
                    fixedKey("⌥", units: 1, unit: unit)
                    key(123).frame(width: unit)
                    VStack(spacing: 3) {
                        key(126, height: 12)
                        key(125, height: 12)
                    }
                    .frame(width: unit)
                    key(124).frame(width: unit)
                }
            }
        }
        .padding(6)
        .frame(height: 6 * Self.rowHeight + 5 * 3 + 12)
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.12)))
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.text("Keyboard shortcuts"))
    }

    private func width(_ units: CGFloat, unit: CGFloat) -> CGFloat {
        unit * units + 3 * (units - 1)
    }

    private let functionSymbols = [
        "sun.min", "sun.max", "rectangle.on.rectangle", "magnifyingglass",
        "mic", "moon", "backward.end", "playpause", "forward.end",
        "speaker.slash", "speaker.wave.1", "speaker.wave.3",
    ]

    private func keyOutline() -> some View {
        ReviewKeycapAppearance.shape.strokeBorder(Color.primary.opacity(0.22), lineWidth: 1)
    }

    private func fixedKey(_ label: String, units: CGFloat, unit: CGFloat) -> some View {
        Text(label)
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .frame(width: width(units, unit: unit), height: Self.rowHeight)
            .overlay(keyOutline())
            .accessibilityHidden(true)
    }

    private func key(_ code: UInt16, height: CGFloat = ReviewKeyboardView.rowHeight) -> some View {
        let actions = map.actions(for: code, preferences: preferences)
        let commands = map.commandBindings(for: code, preferences: commandPreferences)
        // Modifier layers already name the chord in the key's label.
        let titles = actions.map(\.title) + commands.map {
            map.layer == .base ? $0.binding.display + " — " + $0.action.title : $0.action.title
        }
        let label = map.label(for: code)
        let selected = selectedKey == code
        let assigned = !titles.isEmpty
        let unavailable = map.character(for: code) == nil && !assigned
        return Button {
            selectedKey = selected ? nil : code
        } label: {
            Text(label)
                .font(.system(size: 11, weight: assigned ? .medium : .regular))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(maxWidth: .infinity)
                .frame(height: height)
                .modifier(ReviewKeycapAppearance(isSelected: selected, isAssigned: assigned,
                                                 isHighlighted: highlightedKeys.contains(code),
                                                 isUnavailable: unavailable))
        }
        .buttonStyle(.plain)
        .focused(focusedKey, equals: code)
        .disabled(unavailable)
        .accessibilityLabel(map.layer.prefix + (code == 48 ? L10n.text("Tab") : label))
        .accessibilityValue(titles.isEmpty ? L10n.text("No shortcut assigned") : titles.joined(separator: ", "))
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .help(titles.isEmpty ? L10n.text("No shortcut assigned") : map.layer.prefix + label + " — " + titles.joined(separator: ", "))
        .accessibilityIdentifier("louppe.shortcutKey.\(code)")
    }

    private func modifierKey(_ symbol: String, title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(symbol).font(.system(size: 12))
                .frame(maxWidth: .infinity).frame(height: Self.rowHeight)
                .modifier(ReviewKeycapAppearance(isSelected: active, isAssigned: modifierIsAssigned(symbol)))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(active ? L10n.text("On") : L10n.text("Off"))
        .accessibilityAddTraits(active ? [.isSelected] : [])
        .help(title)
        .accessibilityIdentifier("louppe.shortcutModifier.\(symbol)")
    }

    private func modifierIsAssigned(_ symbol: String) -> Bool {
        if CommandShortcutAction.allCases.contains(where: { action in
            commandPreferences.bindings(for: action).contains {
                symbol == "⌘" ? $0.modifiers != .shift : $0.modifiers != .command
            }
        }) { return true }
        guard symbol == "⇧" else { return false }
        var shiftedMap = map
        shiftedMap.layer = .shift
        shiftedMap.modifiedCharacters = map.modifiedCharactersByLayer[.shift] ?? [:]
        return ReviewKeyboardMap.rows.flatMap { $0 }.contains {
            !shiftedMap.actions(for: $0, preferences: preferences).isEmpty
        }
    }
}

private struct ReviewKeycapAppearance: ViewModifier {
    static let shape = RoundedRectangle(cornerRadius: 4)
    let isSelected: Bool
    let isAssigned: Bool
    var isHighlighted = false
    var isUnavailable = false
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let increasedContrast = contrast == .increased
        let selectedInk: Color = colorScheme == .dark || increasedContrast ? .appBackground : .white
        let fill: Color = isSelected ? .louppeAccent
            : isHighlighted ? .louppeAccent.opacity(increasedContrast ? 0.36 : 0.2) : .clear
        let outline: Color = isAssigned ? .louppeAccent
            : .primary.opacity(increasedContrast ? 0.55 : 0.22)
        let stroke = StrokeStyle(lineWidth: increasedContrast && isAssigned ? 2 : 1,
                                 dash: increasedContrast && isUnavailable ? [2, 2] : [])
        content
            .foregroundStyle(isSelected ? selectedInk : Color.primary)
            .background(fill, in: Self.shape)
            .overlay(Self.shape.strokeBorder(outline, style: stroke))
            .contentShape(Self.shape)
    }
}
