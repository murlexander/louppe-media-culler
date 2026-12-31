import SwiftUI

/// What the grid shows: a menu with photos, videos and the file types, and beside it one of the three marks. A
/// second tap takes a mark back, and “All” in the menu a type. It stands in the bar beside the way back, and in a
/// narrow window in a line of its own above the grid.
struct FilterRow: View {
    let counts: FilterCounts
    var isOnCard = false
    var isListing = false
    /// Set for a card with pairs: whether their files are one photo or two.
    var pairs: Pairs?
    /// Set in the bar: how wide the window is.
    var bar: CGFloat?
    @Binding var filter: GridFilter
    @Environment(\.dynamicTypeSize) private var textSize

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
    /// A trip whose photos are all of one type has nothing to choose.
    private var offersTypes: Bool { offersMedia || !kinds.isEmpty || hidesInMenu }

    /// The bar of an upright iPad and the largest text have no room for the button that shows the hidden pictures.
    private var hidesInMenu: Bool { counts.hiddenCount > 0 && (textSize.isAccessibilitySize || bar.map { $0 < GridScreen.wide } == true) }

    struct Pairs {
        /// What lies beside the RAWs: JPEG or HEIF.
        var still: String
        @Binding var isSeparate: Bool
    }

    /// From the roomiest to the tightest.
    private struct Room {
        var hasCounts = true
        var width: CGFloat = 44, padding: CGFloat = 8
        static let all = [Room(), Room(padding: 6), Room(width: 36, padding: 6), Room(hasCounts: false), Room(hasCounts: false, width: 36, padding: 6), Room(hasCounts: false, width: 32, padding: 5)]
    }

    var body: some View {
        Group {
            if let bar { steady(bar < GridScreen.wide ? Room(width: 36, padding: 6) : Room()) } else { line }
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
            ScrollView(.horizontal) { row(Room.all.last!) }
                .scrollIndicators(.hidden)
                .scrollClipDisabled()
                .contentMargins(.horizontal, 12, for: .scrollContent)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 4)
    }

    private func row(_ room: Room, isFull: Bool = false) -> some View {
        // Not in a GlassEffectContainer: there, the glass of the marks took the taps of the menu that opens over it.
        HStack(spacing: 6) {
            if offersTypes { capsule(isOn: isTypeChosen) { types(room, isFull: isFull) } }
            capsule {
                // The signs of the tiles, without words.
                ForEach(GridFilter.Mark.allCases, id: \.self) { mark in
                    segment(nil, room, counts.marks[mark, default: 0], shown: number(at: mark, room, isFull: isFull), symbol: mark.symbol,
                            isOn: filter.mark == mark, fill: mark.fill, label: GridFilter.name(mark), identifier: "filter \(mark)") { filter.toggle(mark) }
                }
            }
            if counts.hiddenCount > 0, !hidesInMenu {
                capsule(isOn: showsHidden) {
                    segment("\(counts.hiddenCount) hidden", room, isAlone: true, isOn: showsHidden, identifier: "hidden", action: toggleHidden)
                }
            }
        }
        .fixedSize()
        .moves(with: filter).moves(with: counts.marks).moves(with: counts.hiddenCount)
    }

    /// Unmarked has none: the title says how many the choice shows. No number says that there are none.
    private func number(at mark: GridFilter.Mark, _ room: Room, isFull: Bool) -> String? {
        guard room.hasCounts, mark != .unmarked else { return nil }
        if isFull { return String(repeating: "0", count: String(counts.total).count) }
        let count = counts.marks[mark, default: 0]
        return count == 0 ? nil : "\(count)"
    }

    /// They come among all others, each at its time and whatever it is marked.
    private var showsHidden: Bool { filter.what == .everything }
    private func toggleHidden() { filter = GridFilter(what: showsHidden ? .all : .everything) }

    /// With `isOn` for one that has a single button: then the colour fills the whole of it.
    private func capsule(isOn: Bool? = nil, @ViewBuilder _ content: () -> some View) -> some View {
        HStack(spacing: 0, content: content).padding(.horizontal, isOn == nil ? 3 : 0)
            .glassEffect(isOn == true ? .regular.tint(.louppeFilledAccent).interactive() : .regular.interactive(), in: .capsule)
            // In the bar, iOS would take a tap on a dimmed mark for one on the bar, and scroll the grid to its start.
            .contentShape(.capsule).onTapGesture {}
    }

    /// `count` is what a tap shows. VoiceOver says it, and none can’t be chosen.
    private func segment(_ text: String?, _ room: Room, _ count: Int? = nil, shown: String? = nil, symbol: String? = nil, isAlone: Bool = false, isOn: Bool,
                         fill: Color = .louppeFilledAccent, label: String? = nil, identifier: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            FilterLabel(text: text, count: shown, symbol: symbol, isOn: isOn, fill: fill, isAlone: isAlone, width: room.width, padding: room.padding)
        }
        .buttonStyle(.plain)
        .disabled(count == 0 && !isOn)
        .accessibilityLabel(label ?? text ?? "")
        .accessibilityValue(count.map(String.init) ?? "")
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .accessibilityIdentifier(identifier)
    }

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

    private var isTypeChosen: Bool { filter.what != .all && filter.what != .everything }

    private func types(_ room: Room, isFull: Bool) -> some View {
        let isChosen = isTypeChosen, several = filter.chosen.count
        let name = isChosen ? GridFilter(what: filter.what).name(besidePairs: counts.hasPairs) : "All"
        // The largest text has no line under the title, so the count stands here.
        let large = name + (!room.hasCounts ? "" : isFull ? " " + String(repeating: "0", count: String(counts.total).count) : " \(counts.matching)")
        return Menu {
            Toggle("All", isOn: Binding { filter.what == .all } set: { _ in filter.what = .all })
            if offersMedia {
                choice("Photos", "\(counts.photos)", .photos).disabled(counts.photos == 0)
                choice("Videos", "\(counts.videos)", .videos).disabled(counts.videos == 0)
            }
            Section { kindChoices }
            if hidesInMenu { Toggle("\(counts.hiddenCount) hidden", isOn: Binding { showsHidden } set: { _ in toggleHidden() }) }
            pairChoices
        } label: {
            FilterLabel(text: textSize.isAccessibilitySize ? large : several > 1 ? "\(several) types" : isChosen ? name : "Type", isOn: isChosen, opensMenu: true, isAlone: true, width: room.width, padding: room.padding)
        }
        .menuOrder(.fixed)
        .buttonStyle(.plain)
        .accessibilityLabel("Type")
        .accessibilityValue("\(name), \(counts.matching)")
        .accessibilityIdentifier("filter type")
    }

    private func howMany(_ kind: FileKind) -> String {
        CardWords.count(counts.kinds[kind, default: 0])
    }
}

private struct FilterLabel: View {
    @Environment(\.isEnabled) private var isEnabled
    var text: String?
    var count: String?
    var symbol: String?
    var isOn: Bool
    var fill = Color.louppeFilledAccent
    var opensMenu = false
    /// Nothing else is in its capsule, which has the colour then.
    var isAlone = false
    var width: CGFloat
    var padding: CGFloat

    var body: some View {
        HStack(spacing: 4) {
            if let symbol { Image(systemName: symbol).imageScale(.medium) }
            if let text { Text(text) }
            if let count { Text(count).rolls(with: count) }
            if opensMenu { Image(systemName: "chevron.down").imageScale(.small) }
        }
        .font(.subheadline.weight(.medium))
        .foregroundStyle(isOn ? .white : .primary)
        .lineLimit(1).fixedSize()
        .padding(.horizontal, isAlone ? padding + 6 : padding)
        .frame(minWidth: width, minHeight: isAlone ? 44 : 36)
        .background(isOn && !isAlone ? fill : .clear, in: .capsule)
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
