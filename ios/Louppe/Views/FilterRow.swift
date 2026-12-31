import SwiftUI

/// What the grid shows: a button in the bar, beside the way back, with a menu of photos, videos, the file types, the
/// hidden pictures and grouping, and of the marks where the bar has no room for them. “All” takes every choice back.
struct FilterMenu: View {
    let counts: FilterCounts
    var isOnCard = false
    var isListing = false
    /// Set for a card with pairs: whether their files are one photo or two.
    var pairs: Pairs?
    /// The marks do not stand beside the button.
    let hasMarks: Bool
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

    /// What this button has chosen. Marks beside it show their own state, and grouping leaves nothing out.
    private var chosen: GridFilter { GridFilter(what: filter.what, mark: hasMarks ? filter.mark : nil) }

    var body: some View {
        let isFiltering = chosen.isOn, name = isFiltering ? chosen.name(besidePairs: counts.hasPairs) : "All"
        return Menu {
            if hasMarks { markChoices }
            Toggle("All", isOn: Binding { !isFiltering } set: { _ in filter = GridFilter(mark: hasMarks ? nil : filter.mark) })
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

/// One of the three marks, to see only photos with it. A second tap takes it back. They stand in the bar beside the
/// menu, and in a narrow window in the menu.
struct FilterRow: View {
    let counts: FilterCounts
    let isWide: Bool
    @Binding var filter: GridFilter

    var body: some View {
        // Full counts keep the row from changing its form when a mark brings one more digit.
        ZStack(alignment: .leading) {
            row(isFull: true).hidden()
            row()
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Filter")
    }

    private func row(isFull: Bool = false) -> some View {
        HStack(spacing: 0) {
            // The signs of the tiles, without words.
            ForEach(GridFilter.Mark.allCases, id: \.self) { mark in
                segment(counts.marks[mark, default: 0], shown: number(at: mark, isFull: isFull), symbol: mark.symbol,
                        isOn: filter.mark == mark, fill: mark.fill, label: GridFilter.name(mark), identifier: "filter \(mark)") { filter.toggle(mark) }
            }
        }
        // Not in a GlassEffectContainer: there, the glass took the taps of the menu that opens over it.
        .padding(.horizontal, 3).modifier(InBar())
        .fixedSize()
        .moves(with: filter).moves(with: counts.marks)
    }

    /// Unmarked has none: the title says how many the choice shows. No number says that there are none.
    private func number(at mark: GridFilter.Mark, isFull: Bool) -> String? {
        guard mark != .unmarked else { return nil }
        if isFull { return String(repeating: "0", count: String(counts.total).count) }
        let count = counts.marks[mark, default: 0]
        return count == 0 ? nil : "\(count)"
    }

    /// `count` is what a tap shows. VoiceOver says it, and none can’t be chosen.
    private func segment(_ count: Int, shown: String?, symbol: String, isOn: Bool,
                         fill: Color, label: String, identifier: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            FilterLabel(count: shown, symbol: symbol, isOn: isOn, fill: fill, width: isWide ? 44 : 36, padding: isWide ? 8 : 6)
        }
        .buttonStyle(.plain)
        .disabled(count == 0 && !isOn)
        .accessibilityLabel(label)
        .accessibilityValue("\(count)")
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .accessibilityIdentifier(identifier)
    }
}

private struct InBar: ViewModifier {
    func body(content: Content) -> some View {
        content.glassEffect(.regular.interactive(), in: .capsule)
            // In the bar, iOS would take a tap on a dimmed mark for one on the bar, and scroll the grid to its start.
            .contentShape(.capsule).onTapGesture {}
    }
}

private struct FilterLabel: View {
    @Environment(\.isEnabled) private var isEnabled
    var count: String?
    var symbol: String
    var isOn: Bool
    var fill: Color
    var width: CGFloat
    var padding: CGFloat

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).imageScale(.medium)
            if let count { Text(count).rolls(with: count) }
        }
        .font(.subheadline.weight(.medium))
        .foregroundStyle(isOn ? .white : .primary)
        .lineLimit(1).fixedSize()
        .padding(.horizontal, padding)
        .frame(minWidth: width, minHeight: 36)
        .background(isOn ? fill : .clear, in: .capsule)
        // On the way from dark to white, the words can't be read.
        .animation(.easeOut(duration: 0.1), value: isOn)
        .opacity(isEnabled ? 1 : 0.4)
        .pointed(.capsule, isOn: isEnabled)
        // The whole height of the row takes the tap.
        .frame(minHeight: 44)
        .contentShape(.rect)
    }
}

private extension GridFilter.Mark {
    var symbol: String { self == .unmarked ? "circle" : self == .yes ? "checkmark" : "xmark" }
    var fill: Color { self == .unmarked ? .louppeFilledAccent : self == .yes ? .yesFill : .noFill }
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
