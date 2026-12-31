import SwiftUI

/// What the grid shows: a button in the bar, beside the way back, with a menu of photos, videos, the file types, the
/// hidden pictures and grouping. “All” takes a type back.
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

    /// Grouping leaves nothing out, so it is no choice here.
    private var isFiltering: Bool { filter.what != .all }

    var body: some View {
        let name = isFiltering ? GridFilter(what: filter.what).name(besidePairs: counts.hasPairs) : "All"
        return Menu {
            Toggle("All", isOn: Binding { filter.what == .all } set: { _ in filter.what = .all })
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
            Label("Filter", systemImage: "line.3.horizontal.decrease")
        }
        .menuOrder(.fixed)
        .tint(isFiltering ? .louppeAccent : .primary)
        .accessibilityLabel("Filter")
        .accessibilityValue("\(name), \(counts.matching)")
        .accessibilityIdentifier("filter type")
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Filter")
    }

    private func howMany(_ kind: FileKind) -> String {
        CardWords.count(counts.kinds[kind, default: 0])
    }
}

/// One of the three marks, to see only photos with it. A second tap takes it back. They stand in the bar beside the
/// menu, and in a narrow window in a line of their own above the grid.
struct FilterRow: View {
    let counts: FilterCounts
    /// Set in the bar: how wide the window is.
    var bar: CGFloat?
    @Binding var filter: GridFilter

    /// From the roomiest to the tightest.
    private struct Room {
        var hasCounts = true
        var width: CGFloat = 44, padding: CGFloat = 8
        static let all = [Room(), Room(padding: 6), Room(width: 36, padding: 6), Room(hasCounts: false)]
    }

    var body: some View {
        Group {
            if let bar {
                steady(bar < GridScreen.wide ? Room(width: 36, padding: 6) : Room())
            } else {
                line
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Filter")
    }

    /// Full counts keep the row from changing its form when a mark brings one more digit.
    private func steady(_ room: Room) -> some View {
        ZStack(alignment: .leading) {
            row(room, isFull: true).hidden()
            row(room)
        }
    }

    private var line: some View {
        ViewThatFits(in: .horizontal) {
            ForEach(Room.all.indices, id: \.self) { steady(Room.all[$0]).padding(.horizontal, 12) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 4)
    }

    private func row(_ room: Room, isFull: Bool = false) -> some View {
        HStack(spacing: 0) {
            // The signs of the tiles, without words.
            ForEach(GridFilter.Mark.allCases, id: \.self) { mark in
                segment(room, counts.marks[mark, default: 0], shown: number(at: mark, room, isFull: isFull), symbol: mark.symbol,
                        isOn: filter.mark == mark, fill: mark.fill, label: GridFilter.name(mark), identifier: "filter \(mark)") { filter.toggle(mark) }
            }
        }
        // Not in a GlassEffectContainer: there, the glass took the taps of the menu that opens over it.
        .padding(.horizontal, 3).modifier(InBar())
        .fixedSize()
        .moves(with: filter).moves(with: counts.marks)
    }

    /// Unmarked has none: the title says how many the choice shows. No number says that there are none.
    private func number(at mark: GridFilter.Mark, _ room: Room, isFull: Bool) -> String? {
        guard room.hasCounts, mark != .unmarked else { return nil }
        if isFull { return String(repeating: "0", count: String(counts.total).count) }
        let count = counts.marks[mark, default: 0]
        return count == 0 ? nil : "\(count)"
    }

    /// `count` is what a tap shows. VoiceOver says it, and none can’t be chosen.
    private func segment(_ room: Room, _ count: Int, shown: String?, symbol: String, isOn: Bool,
                         fill: Color, label: String, identifier: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            FilterLabel(count: shown, symbol: symbol, isOn: isOn, fill: fill, width: room.width, padding: room.padding)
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
