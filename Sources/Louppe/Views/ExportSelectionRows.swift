import SwiftUI

/// Export's Preset row: one ordinary form picker showing the preset the
/// current choices match, or Custom once a checkbox no longer matches one.
/// Custom is shown, not chosen; picking a preset replaces scope, decisions,
/// stars and colors with exactly that preset's selection.
struct ExportPresetPicker: View {
    @Binding var configuration: ExportSelectionConfiguration
    let hasSelection: Bool
    /// Export Keepers… opens on the whole folder, so Keepers keeps that scope.
    let keepersFromWholeFolder: Bool

    private var keeperScope: CleanUpScope { keepersFromWholeFolder ? .all : .filtered }

    private var activePreset: ExportQuickPick? {
        configuration.matchingPreset(hasSelection: hasSelection, keeperScope: keeperScope)
    }

    var body: some View {
        Picker(L10n.text("Preset"), selection: Binding<ExportQuickPick?>(
            get: { activePreset },
            set: { pick in if let pick { choose(pick) } }
        )) {
            Text(L10n.text("Keepers (Yes)")).tag(ExportQuickPick?.some(.keepers))
            Text(L10n.text("4–5 Stars")).tag(ExportQuickPick?.some(.fourFiveStars))
            Text(L10n.text("All Selected")).tag(ExportQuickPick?.some(.allSelected))
                .selectionDisabled(!hasSelection)
            if activePreset == nil {
                Text(L10n.text("Custom")).tag(ExportQuickPick?.none)
            }
        }
        .help(help)
    }

    /// What choosing a menu item does.
    func choose(_ pick: ExportQuickPick) {
        // All Selected has nothing to export without a selection; its menu
        // item is disabled then.
        guard pick != .allSelected || hasSelection else { return }
        configuration = .preset(pick, keeperScope: keeperScope)
    }

    private var help: String {
        switch activePreset {
        case .keepers:
            keepersFromWholeFolder
                ? L10n.text("Yes decisions, with any stars or colors, from the whole folder")
                : L10n.text("Yes decisions, with any stars or colors, from the current filter")
        case .fourFiveStars:
            L10n.text("4 or 5 stars with any decision or color, from the current filter")
        case .allSelected:
            L10n.text("Every explicitly selected item, regardless of decision, stars, or color")
        case nil:
            L10n.text("Decisions, stars, and colors are independent. Items must match every chosen criterion.")
        }
    }
}

/// Export's Decisions row: the row name leads, the Yes/No/Unmarked checkboxes
/// trail, like the Stars and Color rows below it.
struct ExportDecisionsRow: View {
    @Binding var selection: Set<Rating>
    let count: (Rating) -> Int

    var body: some View {
        LabeledContent(L10n.text("Decisions")) {
            HStack(spacing: 12) {
                Self.toggle(.yes, count: count(.yes), label: L10n.text("Yes"), in: $selection)
                Self.toggle(.no, count: count(.no), label: L10n.text("No"), in: $selection)
                Self.toggle(.undecided, count: count(.undecided), label: L10n.text("Unmarked"), in: $selection)
            }
        }
    }

    /// Yes and No carry the green tick and red cross used for decisions.
    static func toggle(_ rating: Rating, count: Int, label: String, in selection: Binding<Set<Rating>>) -> some View {
        Toggle(isOn: Binding {
            selection.wrappedValue.contains(rating)
        } set: { isOn in
            if isOn { selection.wrappedValue.insert(rating) } else { selection.wrappedValue.remove(rating) }
        }) {
            HStack(spacing: 4) {
                switch rating {
                case .yes:
                    Image(systemName: "checkmark")
                        .foregroundStyle(Color(nsColor: RatingBadge.yesFillColor))
                        .accessibilityHidden(true)
                case .no:
                    Image(systemName: "xmark")
                        .foregroundStyle(Color(nsColor: RatingBadge.noFillColor))
                        .accessibilityHidden(true)
                default:
                    EmptyView()
                }
                Text("\(label) (\(L10n.number(count)))")
            }
            // The gap beside the mark toggles too, like the rest of the label.
            .contentShape(Rectangle())
        }
        .toggleStyle(LouppeToggleStyle(.checkbox))
    }
}
