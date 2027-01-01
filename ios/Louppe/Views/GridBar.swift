import SwiftUI

/// The system's bar at the bottom, within reach of the thumb. At the left what the grid shows, and at the right
/// what can be done with the photos it shows.
struct GridBar<Panel: View>: ToolbarContent {
    let counts: FilterCounts
    let filter: GridFilter
    let actions: GridActions
    /// The open panel covers the actions too, and has them at its foot.
    let hidesActions: Bool
    @Binding var isOpen: Bool
    let show: (GridFilter.Mark) -> Void
    @ViewBuilder let panel: () -> Panel

    /// Only the sign, as in Louppe on the Mac. It is in colour while it hides something, and the title says what.
    private var isFiltering: Bool { filter.what != .all || filter.mark == .unmarked }

    var body: some ToolbarContent {
        ToolbarItem(placement: .bottomBar) {
            Button { isOpen.toggle() } label: {
                Label(filter.spoken(counts), systemImage: "line.3.horizontal.decrease")
            }
            .tint(isFiltering ? .louppeAccent : .primary)
            .popover(isPresented: $isOpen, content: panel)
            .accessibilityIdentifier("filter type")
        }
        set(.yes, "Marked Yes", "checkmark", .yesFill, id: "post")
        set(.no, "Marked No", "xmark", .noFill, id: "marked no")
        ToolbarSpacer(.flexible, placement: .bottomBar)
        if !hidesActions {
            if actions.hasShare { ToolbarItemGroup(placement: .bottomBar) { actions.share } }
            if actions.toImport != nil {
                ToolbarSpacer(.fixed, placement: .bottomBar)
                ToolbarItem(placement: .bottomBar) { actions.start }
            }
            if actions.rejects > 0 { ToolbarItem(placement: .bottomBar) { actions.delete } }
        }
    }

    /// The photos with this mark among those of the chosen types. It stays while it is on, or there would be no way back.
    @ToolbarContentBuilder private func set(_ mark: GridFilter.Mark, _ name: String, _ symbol: String, _ color: Color, id: String) -> some ToolbarContent {
        let count = counts.marks[mark, default: 0], isOn = filter.mark == mark
        if count > 0 || isOn {
            ToolbarItem(placement: .bottomBar) {
                Toggle(isOn: Binding { isOn } set: { _ in show(mark) }) {
                    HStack(spacing: 4) {
                        Image(systemName: symbol)
                        // Until all is imported, Import has the number of the picks.
                        if actions.toImport == nil || mark != .yes { Text("\(count)").rolls(with: count) }
                    }
                }
                .tint(color)
                .accessibilityLabel("\(name), \(CardWords.count(count))")
                .accessibilityIdentifier(id)
            }
        }
    }
}

/// What can be done with the photos the grid shows: buttons for the bar and for the foot of its panel.
@MainActor struct GridActions {
    /// On a card: how many picks an import would bring now. Nil when all were imported.
    let toImport: Int?
    /// How many photos Share and an album would take. None while the grid shows others too.
    let shared: Int
    let toAlbum: Int
    /// How many of those marked No can be deleted. None while the grid shows others too.
    let rejects: Int
    let isAlbum: Bool
    let onShare: () -> Void
    let onAlbum: () -> Void
    let onImport: () -> Void
    let onDelete: () -> Void

    var hasShare: Bool { shared > 0 }

    @ViewBuilder var share: some View {
        if toAlbum > 0 { Button("Add to Album", systemImage: "rectangle.stack.badge.plus", action: onAlbum).accessibilityIdentifier("add to album") }
        ShareButton(count: shared, action: onShare)
    }

    /// Without a number when the picks were all imported before and the sheet has to ask about them.
    var start: some View {
        let count = toImport ?? 0
        return Button(action: onImport) { Text(count > 0 ? "Import \(count)" : "Import").rolls(with: count) }
            .buttonStyle(.glassProminent).tint(.louppeFilledAccent)
            .accessibilityIdentifier("import picks")
    }

    var delete: some View {
        Button(action: onDelete) { Text("Delete \(rejects)").rolls(with: rejects) }
            .tint(.no)
            .accessibilityLabel("Delete \(rejects) marked No" + (isAlbum ? " from Photos, not only the album" : ""))
            .accessibilityIdentifier("delete no")
    }
}

private extension GridFilter {
    func spoken(_ counts: FilterCounts) -> String { "Filter, \(isOn ? name(besidePairs: counts.hasPairs) : "All"), \(counts.matching)" }
}

/// The bar once more, at the foot of the panel, which covers it. Each button stays where it was.
struct BarInPanel: View {
    let counts: FilterCounts
    let filter: GridFilter
    let actions: GridActions
    /// Where the panel leaves the right end of the bar free, the actions stay there.
    let hasActions: Bool
    let close: () -> Void
    let show: (GridFilter.Mark) -> Void

    var body: some View {
        HStack(spacing: 2) {
            Button(action: close) { Image(systemName: "line.3.horizontal.decrease").frame(width: 56, height: 48).contentShape(.rect) }
                .foregroundStyle(filter.what != .all || filter.mark == .unmarked ? Color.louppeAccent : .primary)
                .accessibilityLabel(filter.spoken(counts)).accessibilityIdentifier("filter type")
            set(.yes, "Marked Yes", "checkmark", .yes, .yesFill, id: "post")
            set(.no, "Marked No", "xmark", .no, .noFill, id: "marked no")
            if hasActions {
                Spacer(minLength: 0)
                Group {
                    if actions.hasShare { actions.share.labelStyle(.iconOnly).frame(minWidth: 44, minHeight: 48).contentShape(.rect) }
                    if actions.rejects > 0 { actions.delete.foregroundStyle(Color.no).frame(minHeight: 48).contentShape(.rect) }
                }
                .fixedSize().foregroundStyle(Color.louppeAccent)
                if actions.toImport != nil { actions.start.fixedSize() }
            }
        }
        .buttonStyle(.plain)
        .font(.body.weight(.medium))
        // As far as the system's bar lets its own grow.
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

    @ViewBuilder private func set(_ mark: GridFilter.Mark, _ name: String, _ symbol: String, _ color: Color, _ fill: Color, id: String) -> some View {
        let count = counts.marks[mark, default: 0], isOn = filter.mark == mark
        if count > 0 || isOn {
            Button { show(mark) } label: {
                HStack(spacing: 4) {
                    Image(systemName: symbol)
                    if actions.toImport == nil || mark != .yes { Text("\(count)").monospacedDigit().rolls(with: count) }
                }
                .foregroundStyle(isOn ? .white : color)
                .padding(.horizontal, 10).frame(minWidth: 44, minHeight: 36)
                .background(isOn ? fill : .clear, in: .capsule)
                .padding(.horizontal, 3).frame(minHeight: 48)
                .contentShape(.rect)
            }
            .accessibilityLabel("\(name), \(CardWords.count(count))").accessibilityAddTraits(isOn ? .isSelected : []).accessibilityIdentifier(id)
        }
    }
}
