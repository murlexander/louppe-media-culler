import SwiftUI

/// What the grid shows: a button in the bar, beside the way back, with a menu of the marks, photos, videos, the file
/// types, the hidden pictures and grouping. “All” takes every choice back.
struct FilterMenu: View {
    let counts: FilterCounts
    var isOnCard = false
    var isListing = false
    /// Set for a card with pairs: whether their files are one photo or two.
    var pairs: Pairs?
    @Binding var filter: GridFilter
    @Binding var isGrouped: Bool

    /// A card has both from the start, dimmed while there are none, so that the menu is there at once and
    /// nothing moves under a thumb.
    private var offersMedia: Bool { isOnCard || counts.offersMedia }
    /// Files of a pair are found one after the other, so types come and go until a card’s list is complete.
    /// Seen apart they stay what they are. A card with pairs names its type even where there is no other.
    private var kinds: [FileKind] {
        if isListing, filter.chosen.isEmpty, pairs?.isSeparate != true { return [] }
        let offered = counts.offeredKinds
        return pairs == nil || offered.contains { $0.video == nil } ? offered : counts.allKinds.filter { $0.video == nil } + offered
    }

    struct Pairs {
        /// What lies beside the RAWs: JPEG or HEIF.
        var still: String
        @Binding var isSeparate: Bool
    }

    /// They come among all others, each at its time and whatever it is marked.
    private var showsHidden: Bool { filter.what == .everything }
    private func toggleHidden() { filter = GridFilter(what: showsHidden ? .all : .everything) }

    /// He may choose several, so the menu stays open.
    private var kindChoices: some View {
        ForEach(kinds, id: \.self) { kind in
            Toggle(isOn: Binding { filter.chosen.contains(kind) } set: { _ in filter.toggle(kind) }) {
                Text(kind.name(besidePairs: counts.hasPairs))
                Text(howMany(kind))
            }
        }
        .menuActionDismissBehavior(.disabled)
    }

    @ViewBuilder private var pairChoices: some View {
        if let pairs {
            Section {
                Toggle("RAW and \(pairs.still) Separately", isOn: Binding { pairs.isSeparate } set: { _ in pairs.isSeparate = true })
                Toggle("RAW + \(pairs.still) as One Photo", isOn: Binding { !pairs.isSeparate } set: { _ in pairs.isSeparate = false })
            }
        }
    }

    private func choice(_ name: String, _ detail: String, _ what: GridFilter.What) -> some View {
        Toggle(isOn: Binding { filter.what == what } set: { _ in filter.toggle(what) }) {
            Text(name)
            Text(detail)
        }
    }

    /// The signs of the tiles, side by side. None can’t be chosen.
    private var markChoices: some View {
        ControlGroup {
            ForEach(GridFilter.Mark.allCases, id: \.self) { mark in
                let count = counts.marks[mark, default: 0], isOn = filter.mark == mark
                let name = mark == .unmarked ? "Unmarked" : mark == .yes ? "Yes" : "No"
                Toggle(isOn: Binding { isOn } set: { _ in filter.toggle(mark) }) {
                    Label(mark == .unmarked || count == 0 ? name : "\(count) \(name)", systemImage: mark.symbol)
                }
                .disabled(count == 0 && !isOn)
            }
        }
        // Not in the colour of the button.
        .tint(.primary)
    }

    var body: some View {
        // Grouping leaves nothing out.
        let isFiltering = filter.isOn, name = isFiltering ? filter.name(besidePairs: counts.hasPairs) : "All"
        return Menu {
            markChoices
            Toggle("All", isOn: Binding { !isFiltering } set: { _ in filter = GridFilter() })
            if offersMedia {
                choice("Photos", "\(counts.photos)", .photos).disabled(counts.photos == 0)
                choice("Videos", "\(counts.videos)", .videos).disabled(counts.videos == 0)
            }
            Section { kindChoices }
            if counts.hiddenCount > 0 { Section { Toggle("Show \(counts.hiddenCount) Hidden", isOn: Binding { showsHidden } set: { _ in toggleHidden() }) } }
            pairChoices
            Section { Toggle("Group Similar", isOn: $isGrouped).accessibilityIdentifier("group") }
        } label: {
            // Only the sign, as in Louppe on the Mac. It is in colour while a choice is on, and the title says which.
            // VoiceOver reads these words: a button in the bar has no value of its own.
            Label("Filter, \(name), \(counts.matching)", systemImage: "line.3.horizontal.decrease")
        }
        .menuOrder(.fixed)
        .tint(isFiltering ? .louppeAccent : .primary)
        .accessibilityIdentifier("filter type")
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }

    private func howMany(_ kind: FileKind) -> String {
        CardWords.count(counts.kinds[kind, default: 0])
    }
}

private extension GridFilter.Mark {
    var symbol: String { self == .unmarked ? "circle" : self == .yes ? "checkmark" : "xmark" }
}

/// In place of the grid when the filter leaves nothing.
struct FilterEmpty: View {
    let filter: GridFilter
    let counts: FilterCounts
    let all: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: filter.mark == .unmarked ? "checkmark.circle" : "line.3.horizontal.decrease")
        } actions: {
            Button(counts.total == 0 ? "Show All" : "Show All \(counts.total)", action: all).buttonStyle(.glass).controlSize(.large).accessibilityIdentifier("show all")
        }
    }

    private var title: String {
        switch filter.mark {
        case .unmarked: "Nothing Left to Mark"
        case .yes: "Nothing Marked Yes"
        case .no: "Nothing Marked No"
        case nil: "Nothing to Show"
        }
    }
}
