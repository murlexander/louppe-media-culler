import SwiftUI

/// What the grid shows, in one line above it. Photos, videos and the three marks are a tap each, and a
/// second tap takes the choice back. File types are a menu, because a card may hold many. “All” is lit
/// while nothing is left out, and leads back from any choice.
struct FilterRow: View {
    let counts: FilterCounts
    @Binding var filter: GridFilter
    @State private var hasRoom = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var kind: FileKind? { if case .kind(let kind) = filter.what { kind } else { nil } }

    var body: some View {
        ScrollViewReader { row in
            line
                .onGeometryChange(for: Bool.self) { $0.size.width > 680 } action: { hasRoom = $0 }
                .onChange(of: filter) {
                    // What he chose is in full view, and its count with it.
                    guard let end = kind != nil ? "type" : filter.what == .hidden || filter.what == .everything ? "hidden" : filter.isOn ? nil : "media" else { return }
                    withAnimation(reduceMotion ? nil : .smooth) { row.scrollTo(end) }
                }
        }
    }

    private var line: some View {
        ScrollView(.horizontal) {
            GlassEffectContainer(spacing: 4) {
                HStack(spacing: 6) {
                    capsule {
                        segment("All", isOn: !filter.isOn, isQuiet: true, identifier: "filter all") { filter = GridFilter() }
                        if counts.offersMedia {
                            segment("Photos", counts.photos, isOn: filter.what == .photos, identifier: "filter photos") { filter.toggle(.photos) }
                            segment("Videos", counts.videos, isOn: filter.what == .videos, identifier: "filter videos") { filter.toggle(.videos) }
                        }
                    }
                    .id("media")
                    capsule {
                        // The signs of the tiles, so that the line stays one line. A wide line has room for the words too.
                        ForEach(GridFilter.Mark.allCases, id: \.self) { mark in
                            segment(hasRoom ? mark.word : nil, counts.marks[mark, default: 0], symbol: mark.symbol, isOn: filter.mark == mark, fill: mark.fill,
                                    label: GridFilter.name(mark), identifier: "filter \(mark)") { filter.toggle(mark) }
                        }
                    }
                    if !counts.offeredKinds.isEmpty { capsule { types }.id("type") }
                    if counts.hiddenCount > 0 {
                        capsule {
                            segment("\(counts.hiddenCount) hidden", symbol: filter.what == .everything ? "eye" : "eye.slash", isOn: filter.what == .hidden || filter.what == .everything,
                                    label: "\(counts.hiddenCount) hidden", identifier: "hidden") {
                                // All of them, whatever they are marked.
                                filter = GridFilter(what: filter.what == .hidden || filter.what == .everything ? .all : .hidden)
                            }
                        }
                        .id("hidden")
                    }
                }
            }
            .padding(.vertical, 4)
        }
        .scrollIndicators(.hidden)
        .scrollClipDisabled()
        .scrollBounceBehavior(.basedOnSize)
        .contentMargins(.horizontal, 12, for: .scrollContent)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Filter")
    }

    private func capsule(@ViewBuilder _ content: () -> some View) -> some View {
        HStack(spacing: 0, content: content).padding(.horizontal, 3).glassEffect(.regular.interactive(), in: .capsule)
    }

    private func segment(_ text: String?, _ count: Int? = nil, symbol: String? = nil, isOn: Bool, isQuiet: Bool = false, fill: Color = .louppeFilledAccent,
                         label: String? = nil, identifier: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            FilterLabel(text: text, count: count, symbol: symbol, isOn: isOn, isQuiet: isQuiet, fill: fill)
        }
        .buttonStyle(.plain)
        .disabled(count == 0 && !isOn)
        .accessibilityLabel(label ?? text ?? "")
        .accessibilityValue(count.map(String.init) ?? "")
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .accessibilityIdentifier(identifier)
    }

    private var types: some View {
        Menu {
            ForEach(counts.offeredKinds, id: \.self) { kind in
                Toggle(isOn: Binding { self.kind == kind } set: { _ in filter.toggle(.kind(kind)) }) {
                    Text(kind.name(besidePairs: counts.hasPairs))
                    Text(meaning(of: kind))
                }
            }
        } label: {
            FilterLabel(text: kind?.name(besidePairs: counts.hasPairs) ?? "Type", count: kind.map { counts.kinds[$0, default: 0] }, isOn: kind != nil, opensMenu: true)
        }
        .menuOrder(.fixed)
        .buttonStyle(.plain)
        .accessibilityLabel("File type")
        .accessibilityValue(kind.map { "\($0.name(besidePairs: counts.hasPairs)), \(counts.kinds[$0, default: 0])" } ?? "All")
        .accessibilityIdentifier("filter type")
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
    var count: Int?
    var symbol: String?
    var isOn: Bool
    var isQuiet = false
    var fill = Color.louppeFilledAccent
    var opensMenu = false

    var body: some View {
        HStack(spacing: 4) {
            if let symbol { Image(systemName: symbol).imageScale(.medium) }
            if let text { Text(text) }
            if let count { Text("\(count)").monospacedDigit().foregroundStyle(isOn && !isQuiet ? .white : text == nil ? .primary : Color.quiet).contentTransition(.numericText()) }
            if opensMenu { Image(systemName: "chevron.down").imageScale(.small) }
        }
        .font(.subheadline.weight(.medium))
        .foregroundStyle(isOn && !isQuiet ? .white : .primary)
        .lineLimit(1).fixedSize()
        .padding(.horizontal, 8)
        .frame(minWidth: 36, minHeight: 36)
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
