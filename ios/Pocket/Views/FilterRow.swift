import SwiftUI

/// What the grid shows, in one line above it: one of all, photos, videos or a file type, and beside it one
/// of the three marks. A second tap takes a choice back. “All” is lit while nothing is left out, and leads
/// back from any choice.
struct FilterRow: View {
    let counts: FilterCounts
    var isOnCard = false
    var isListing = false
    /// Set for a card with pairs: whether their files are one photo or two.
    var pairs: Pairs?
    @Binding var filter: GridFilter
    @Environment(\.dynamicTypeSize) private var textSize

    private var kind: FileKind? { if case .kind(let kind) = filter.what { kind } else { nil } }
    /// A card has both from the start, dimmed while there are none, so that nothing moves under a thumb.
    private var offersMedia: Bool { isOnCard || counts.offersMedia }
    /// Files of a pair are found one after the other, so types come and go until a card’s list is complete.
    /// Seen apart they stay what they are. A card with pairs names its type even where there is no other.
    private var kinds: [FileKind] {
        if isListing, kind == nil, pairs?.isSeparate != true { return [] }
        let offered = counts.offeredKinds
        return pairs == nil || offered.contains { $0.video == nil } ? offered : counts.allKinds.filter { $0.video == nil } + offered
    }
    /// The menu keeps its place while a card is being read, dimmed until it has something to say.
    private var offersTypes: Bool { !kinds.isEmpty || pairs != nil || isOnCard && isListing }

    struct Pairs {
        /// What lies beside the RAWs: JPEG or HEIF.
        var still: String
        @Binding var isSeparate: Bool
    }

    /// From the roomiest to the tightest.
    private struct Room {
        var hasWords = false, hasCounts = true, saysHidden = true
        var width: CGFloat = 44, padding: CGFloat = 8
        static let all = [Room(hasWords: true), Room(), Room(padding: 6), Room(width: 36, padding: 6), Room(hasCounts: false), Room(hasCounts: false, padding: 5), Room(hasCounts: false, width: 36, padding: 6),
                          Room(hasCounts: false, saysHidden: false, width: 36, padding: 6)]
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            ForEach(Room.all.indices, id: \.self) { index in
                // Full counts keep the row from changing its form when a mark brings one more digit.
                ZStack(alignment: .leading) {
                    row(Room.all[index], isFull: true).hidden()
                    row(Room.all[index])
                }
                .padding(.horizontal, 12)
            }
            ScrollView(.horizontal) { row(Room.all.last!) }
                .scrollIndicators(.hidden)
                .scrollClipDisabled()
                .contentMargins(.horizontal, 12, for: .scrollContent)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 4)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Filter")
    }

    private func row(_ room: Room, isFull: Bool = false) -> some View {
        GlassEffectContainer(spacing: 4) {
            HStack(spacing: 6) {
                if textSize.isAccessibilitySize {
                    capsule { oneMenu(room) }
                } else {
                    capsule {
                        segment("All", room, isOn: !filter.isOn, isQuiet: true, identifier: "filter all") { filter = GridFilter() }
                        if offersMedia {
                            segment("Photos", room, counts.photos, isOn: filter.what == .photos, identifier: "filter photos") { filter.toggle(.photos) }
                            segment("Videos", room, counts.videos, isOn: filter.what == .videos, identifier: "filter videos") { filter.toggle(.videos) }
                        }
                        if offersTypes { types(room) }
                    }
                }
                capsule {
                    // The signs of the tiles, so that the line stays one line. A wide one has room for the words too.
                    ForEach(GridFilter.Mark.allCases, id: \.self) { mark in
                        segment(room.hasWords ? mark.word : nil, room, counts.marks[mark, default: 0], shown: number(at: mark, room, isFull: isFull), symbol: mark.symbol,
                                isOn: filter.mark == mark, fill: mark.fill, label: GridFilter.name(mark), identifier: "filter \(mark)") { filter.toggle(mark) }
                    }
                }
                if counts.hiddenCount > 0, !textSize.isAccessibilitySize {
                    capsule {
                        segment("\(counts.hiddenCount)\(room.saysHidden ? " hidden" : "")", room, symbol: filter.what == .everything ? "eye" : "eye.slash", isOn: showsHidden,
                                label: "\(counts.hiddenCount) hidden", identifier: "hidden", action: toggleHidden)
                    }
                }
            }
        }
        .fixedSize()
    }

    /// Unmarked has none: the title says how many the choice shows. No number says that there are none.
    private func number(at mark: GridFilter.Mark, _ room: Room, isFull: Bool) -> String? {
        guard room.hasCounts, mark != .unmarked else { return nil }
        if isFull { return String(repeating: "0", count: String(counts.total).count) }
        let count = counts.marks[mark, default: 0]
        return count == 0 ? nil : "\(count)"
    }

    private var showsHidden: Bool { filter.what == .hidden || filter.what == .everything }
    /// All of them, whatever they are marked.
    private func toggleHidden() { filter = GridFilter(what: showsHidden ? .all : .hidden) }

    private func capsule(@ViewBuilder _ content: () -> some View) -> some View {
        HStack(spacing: 0, content: content).padding(.horizontal, 3).glassEffect(.regular.interactive(), in: .capsule)
    }

    /// `count` is what a tap shows. VoiceOver says it, and none can’t be chosen.
    private func segment(_ text: String?, _ room: Room, _ count: Int? = nil, shown: String? = nil, symbol: String? = nil, isOn: Bool, isQuiet: Bool = false,
                         fill: Color = .louppeFilledAccent, label: String? = nil, identifier: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            FilterLabel(text: text, count: shown, symbol: symbol, isOn: isOn, isQuiet: isQuiet, fill: fill, width: room.width, padding: room.padding)
        }
        .buttonStyle(.plain)
        .disabled(count == 0 && !isOn)
        .accessibilityLabel(label ?? text ?? "")
        .accessibilityValue(count.map(String.init) ?? "")
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .accessibilityIdentifier(identifier)
    }

    private func types(_ room: Room) -> some View {
        Menu {
            Section {
                kindChoices
                // A card lists its videos here too, so that every type has its count in one place.
                if isOnCard, counts.hasVideos, !kinds.isEmpty, !kinds.contains(where: { $0.video != nil }) { choice("Videos", CardWords.count(0, counts.videos), .videos) }
            }
            pairChoices
        } label: {
            // The title has the count, and a lit choice is known to open again.
            FilterLabel(text: kind?.name(besidePairs: counts.hasPairs) ?? "Type", isOn: kind != nil, opensMenu: kind == nil, width: room.width, padding: room.padding)
        }
        .menuOrder(.fixed)
        .buttonStyle(.plain)
        .disabled(kinds.isEmpty && pairs == nil)
        .accessibilityLabel("File type")
        .accessibilityValue(kind.map { "\($0.name(besidePairs: counts.hasPairs)), \(counts.kinds[$0, default: 0])" } ?? "All")
        .accessibilityIdentifier("filter type")
    }

    private var kindChoices: some View {
        ForEach(kinds, id: \.self) { kind in choice(kind.name(besidePairs: counts.hasPairs), meaning(of: kind), .kind(kind)) }
    }

    @ViewBuilder private var pairChoices: some View {
        if let pairs {
            Section {
                Toggle("RAW + \(pairs.still) as One Photo", isOn: Binding { !pairs.isSeparate } set: { _ in pairs.isSeparate = false })
                Toggle(isOn: Binding { pairs.isSeparate } set: { _ in pairs.isSeparate = true }) {
                    Text("RAW and \(pairs.still) Separately")
                    Text("Each file has its own mark and can be filtered")
                }
            }
        }
    }

    private func choice(_ name: String, _ detail: String, _ what: GridFilter.What) -> some View {
        Toggle(isOn: Binding { filter.what == what } set: { _ in filter.toggle(what) }) {
            Text(name)
            Text(detail)
        }
    }

    /// The largest text has no room for a row of names, nor for a line under the title. One menu holds them
    /// all and shows what is chosen, with its count.
    private func oneMenu(_ room: Room) -> some View {
        let name = switch filter.what {
        case .all: "All"
        case .hidden: "Hidden"
        case .everything: "With hidden"
        default: GridFilter(what: filter.what).name(besidePairs: counts.hasPairs)
        }
        return Menu {
            Toggle("All", isOn: Binding { !filter.isOn } set: { _ in filter = GridFilter() })
            if offersMedia {
                choice("Photos", "\(counts.photos)", .photos).disabled(counts.photos == 0)
                choice("Videos", "\(counts.videos)", .videos).disabled(counts.videos == 0)
            }
            kindChoices
            if counts.hiddenCount > 0 { Toggle("\(counts.hiddenCount) hidden", isOn: Binding { showsHidden } set: { _ in toggleHidden() }) }
            pairChoices
        } label: {
            FilterLabel(text: "\(name) \(counts.matching)", isOn: filter.what != .all, opensMenu: true, width: room.width, padding: room.padding)
        }
        .menuOrder(.fixed)
        .buttonStyle(.plain)
        .accessibilityLabel("Show")
        .accessibilityValue("\(name), \(counts.matching)")
        .accessibilityIdentifier("filter menu")
    }

    /// Says for each type what is counted: a photo with two files is one photo, and only there.
    private func meaning(of kind: FileKind) -> String {
        let count = counts.kinds[kind, default: 0]
        let words = kind.video == nil ? CardWords.count(count) : CardWords.count(0, count)
        return kind.isPair ? "\(words) with both files" : counts.hasPairs && kind.video == nil ? "\(words) with this file alone" : words
    }
}

private struct FilterLabel: View {
    @Environment(\.isEnabled) private var isEnabled
    var text: String?
    var count: String?
    var symbol: String?
    var isOn: Bool
    var isQuiet = false
    var fill = Color.louppeFilledAccent
    var opensMenu = false
    var width: CGFloat
    var padding: CGFloat

    var body: some View {
        HStack(spacing: 4) {
            if let symbol { Image(systemName: symbol).imageScale(.medium) }
            if let text { Text(text) }
            if let count { Text(count).monospacedDigit().contentTransition(.numericText()) }
            if opensMenu { Image(systemName: "chevron.down").imageScale(.small) }
        }
        .font(.subheadline.weight(.medium))
        .foregroundStyle(isOn && !isQuiet ? .white : .primary)
        .lineLimit(1).fixedSize()
        .padding(.horizontal, padding)
        .frame(minWidth: width, minHeight: 36)
        .background(isOn ? (isQuiet ? Color.primary.opacity(0.12) : fill) : .clear, in: .capsule)
        .opacity(isEnabled ? 1 : 0.4)
        // The whole height of the row takes the tap.
        .frame(minHeight: 44)
        .contentShape(.rect)
    }
}

private extension GridFilter.Mark {
    var symbol: String { self == .unmarked ? "circle" : self == .yes ? "checkmark" : "xmark" }
    var word: String { self == .unmarked ? "Unmarked" : self == .yes ? "Yes" : "No" }
    var fill: Color { self == .unmarked ? .louppeFilledAccent : self == .yes ? .yesFill : .noFill }
}

/// In place of the grid when the filter leaves nothing.
struct FilterEmpty: View {
    let filter: GridFilter
    let counts: FilterCounts
    let all: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label(words.title, systemImage: filter.mark == .unmarked ? "checkmark.circle" : "line.3.horizontal.decrease")
        } description: {
            Text(words.text).foregroundStyle(Color.quiet)
        } actions: {
            Button("Show All \(counts.total)", action: all).buttonStyle(.glass).controlSize(.large).accessibilityIdentifier("show all")
        }
    }

    private var words: (title: String, text: String) {
        switch filter.mark {
        case .unmarked: ("Nothing Left to Mark", "Everything this filter covers is marked Yes or No.")
        case .yes: ("Nothing Marked Yes", "Hold a photo and slide up to mark it.")
        case .no: ("Nothing Marked No", "Hold a photo and slide down to mark it.")
        case nil: ("Nothing to Show", "Nothing here fits this filter.")
        }
    }
}
