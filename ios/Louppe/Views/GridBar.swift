import SwiftUI

/// The system's bar at the bottom, within reach of the thumb. At the left what the grid shows, and at the right
/// what can be done with the photos it shows.
struct GridBar: ToolbarContent {
    let counts: FilterCounts
    let filter: GridFilter
    let actions: GridActions
    @Binding var isOpen: Bool
    let show: (GridFilter.Mark) -> Void

    /// Only the sign, as in Louppe on the Mac. It is in colour while it hides something, and the title says what.
    private var isFiltering: Bool { filter.what != .all || filter.mark == .unmarked }

    var body: some ToolbarContent {
        // The button becomes the panel, and the rest of the bar goes with it. Without anything in it the bar would
        // give its room to the grid, and the photos would jump.
        if isOpen {
            ToolbarItem(placement: .bottomBar) { Color.clear.frame(width: 24, height: 24).accessibilityHidden(true) }.sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement: .bottomBar) {
                Button { isOpen = true } label: {
                    Label(filter.spoken(counts), systemImage: "line.3.horizontal.decrease")
                }
                .tint(isFiltering ? .louppeAccent : .primary)
                .accessibilityIdentifier("filter type")
            }
            set(.yes, "Marked Yes", "checkmark", .yesFill, id: "post")
            set(.no, "Marked No", "xmark", .noFill, id: "marked no")
        }
        // An iPad would put the filter button in the middle without this.
        ToolbarSpacer(.flexible, placement: .bottomBar)
        if !isOpen {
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
                // The fill lies under white. By itself on the glass it is too dark to read.
                .tint(isOn ? color : mark == .yes ? .yes : .no)
                .accessibilityLabel("\(name), \(CardWords.count(count))")
                .accessibilityIdentifier(id)
            }
        }
    }
}

/// What can be done with the photos the grid shows: the buttons at the right of the bar.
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
        // iOS 26 writes it in black in a dark bar.
        return Button(action: onImport) { Text(count > 0 ? "Import \(count)" : "Import").rolls(with: count).foregroundStyle(.white) }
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
