import SwiftUI

/// The system's bar at the bottom, within reach of the thumb. At the left what the grid shows, and at the right
/// what can be done with the photos it shows.
struct GridBar<Panel: View>: ToolbarContent {
    let counts: FilterCounts
    let filter: GridFilter
    /// On a card: how many picks an import would bring now. Nil when all were imported.
    let toImport: Int?
    /// How many photos Share and an album would take.
    let shared: Int
    let toAlbum: Int
    /// How many of those marked No can be deleted.
    let rejects: Int
    let isAlbum: Bool
    @Binding var isOpen: Bool
    let show: (GridFilter.Mark) -> Void
    let share: () -> Void
    let album: () -> Void
    let start: () -> Void
    let delete: () -> Void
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
        if filter.mark == .yes, shared > 0 {
            ToolbarItemGroup(placement: .bottomBar) {
                if toAlbum > 0 { Button("Add to Album", systemImage: "rectangle.stack.badge.plus", action: album).accessibilityIdentifier("add to album") }
                ShareButton(count: shared, action: share)
            }
        }
        if let toImport {
            ToolbarSpacer(.fixed, placement: .bottomBar)
            ToolbarItem(placement: .bottomBar) {
                // Without a number when the picks were all imported before and the sheet has to ask about them.
                Button(action: start) { Text(toImport > 0 ? "Import \(toImport)" : "Import").rolls(with: toImport) }
                    .buttonStyle(.glassProminent).tint(.louppeFilledAccent)
                    .accessibilityIdentifier("import picks")
            }
        }
        if filter.mark == .no, rejects > 0 {
            ToolbarItem(placement: .bottomBar) {
                Button(action: delete) { Text("Delete \(rejects)").rolls(with: rejects) }
                    .tint(.no)
                    .accessibilityLabel("Delete \(rejects) marked No" + (isAlbum ? " from Photos, not only the album" : ""))
                    .accessibilityIdentifier("delete no")
            }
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
                        if toImport == nil || mark != .yes { Text("\(count)").rolls(with: count) }
                    }
                }
                .tint(color)
                .accessibilityLabel("\(name), \(CardWords.count(count))")
                .accessibilityIdentifier(id)
            }
        }
    }
}

private extension GridFilter {
    func spoken(_ counts: FilterCounts) -> String { "Filter, \(isOn ? name(besidePairs: counts.hasPairs) : "All"), \(counts.matching)" }
}

/// The left end of the bar once more, at the foot of the panel, which covers it. Each button stays where it was.
struct BarInPanel: View {
    let counts: FilterCounts
    let filter: GridFilter
    /// Import has the number of the picks, as in the bar.
    let hidesYes: Bool
    let close: () -> Void
    let show: (GridFilter.Mark) -> Void

    var body: some View {
        HStack(spacing: 2) {
            Button(action: close) { Image(systemName: "line.3.horizontal.decrease").frame(width: 56, height: 48).contentShape(.rect) }
                .foregroundStyle(filter.what != .all || filter.mark == .unmarked ? Color.louppeAccent : .primary)
                .accessibilityLabel(filter.spoken(counts)).accessibilityIdentifier("filter type")
            set(.yes, "Marked Yes", "checkmark", .yes, .yesFill, id: "post")
            set(.no, "Marked No", "xmark", .no, .noFill, id: "marked no")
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
                    if mark != .yes || !hidesYes { Text("\(count)").monospacedDigit().rolls(with: count) }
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
