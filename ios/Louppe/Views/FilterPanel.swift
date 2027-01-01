import SwiftUI

/// What the filter button opens: what the grid shows, and the ways to clean up. Only the contents, for whatever
/// glass they stand on. The thumb comes from below, so what is used most is at the bottom.
struct FilterPanel: View {
    /// One way to clean up. The list starts with what stands farthest from the thumb.
    struct Cleanup: Identifiable {
        var title: String
        var detail = ""
        var role: ButtonRole?
        var isOn = true
        let action: () -> Void
        var id: String { title }
    }

    struct Pairs {
        /// What lies beside the RAWs: JPEG or HEIF.
        var still: String
        @Binding var isSeparate: Bool
    }

    let counts: FilterCounts
    @Binding var filter: GridFilter
    @Binding var isGrouped: Bool
    /// Set for a card with pairs: whether their files are one photo or two.
    var pairs: Pairs?
    var isOnCard = false
    var isListing = false
    var cleanup: [Cleanup] = []
    let show: (GridFilter.Mark) -> Void
    @Environment(\.dynamicTypeSize) private var textSize

    /// A card has both from the start, dimmed while there are none, so that nothing moves under a thumb.
    private var offersMedia: Bool { isOnCard || counts.offersMedia }
    /// Files of a pair are found one after the other, so types come and go until a card’s list is complete.
    /// Seen apart they stay what they are. A card with pairs names its type even where there is no other.
    private var kinds: [FileKind] {
        if isListing, filter.chosen.isEmpty, pairs?.isSeparate != true { return [] }
        let offered = counts.offeredKinds
        return pairs == nil || offered.contains { $0.video == nil } ? offered : counts.allKinds.union(offered).sorted(by: FileKind.comesFirst)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !cleanup.isEmpty {
                ForEach(cleanup) { row($0) }
                line
            }
            switches
            line
            VStack(alignment: .leading, spacing: 8) {
                if !kinds.isEmpty { Wrap(spacing: 8) { ForEach(kinds, id: \.self, content: chip) } }
                if offersMedia {
                    pair {
                        choice("Photos", counts.photos, isOn: filter.what == .photos) { filter.toggle(.photos) }
                        choice("Videos", counts.videos, isOn: filter.what == .videos) { filter.toggle(.videos) }
                    }
                }
                pair {
                    choice("All", nil, isOn: !filter.isOn) { filter = GridFilter() }
                    choice("Unmarked", counts.marks[.unmarked, default: 0], isOn: filter.mark == .unmarked) { filter.toggle(.unmarked) }
                }
                if marked(.yes) || marked(.no) {
                    pair {
                        choice("Yes", counts.marks[.yes, default: 0], isOn: filter.mark == .yes) { show(.yes) }
                        choice("No", counts.marks[.no, default: 0], isOn: filter.mark == .no) { show(.no) }
                    }
                }
            }
            .toggleStyle(ChipStyle())
            .padding(.top, 8)
        }
        .foregroundStyle(.primary)
        .padding(.horizontal, 16)
    }

    private var line: some View { Divider().padding(.vertical, 4) }

    // MARK: Cleaning up

    private func row(_ item: Cleanup) -> some View {
        Button(role: item.role, action: item.action) {
            beside {
                Text(item.title).foregroundStyle(item.role == .destructive ? Color.no : .primary)
                Text(item.detail).font(.subheadline).foregroundStyle(Color.quietOnGlass).monospacedDigit()
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .pointed(.rect(cornerRadius: 12))
            .contentShape(.rect)
        }
        .buttonStyle(Pressed())
        .disabled(!item.isOn)
    }

    /// Name and detail in one line, or the detail below where there is no room for both.
    private func beside(@ViewBuilder _ parts: () -> some View) -> some View {
        let parts = parts()
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { parts.lineLimit(1).fixedSize() }
            VStack(alignment: .leading, spacing: 2) { parts }.padding(.vertical, 6)
        }
    }

    // MARK: Switches

    @ViewBuilder private var switches: some View {
        if let pairs { toggle("RAW + \(pairs.still) as One Photo", Binding { !pairs.isSeparate } set: { pairs.isSeparate = !$0 }) }
        toggle("Group Similar", $isGrouped).accessibilityIdentifier("group")
        if counts.hiddenCount > 0 {
            // They come among all others, each at its time and whatever it is marked.
            toggle("Show \(counts.hiddenCount) Hidden", Binding { filter.what == .everything } set: { filter.what = $0 ? .everything : .all })
        }
    }

    private func toggle(_ name: String, _ isOn: Binding<Bool>) -> some View {
        Toggle(name, isOn: isOn).tint(.louppeFilledAccent).frame(minHeight: 48)
    }

    // MARK: Choices

    private func marked(_ mark: GridFilter.Mark) -> Bool { counts.marks[mark, default: 0] > 0 || filter.mark == mark }

    /// Two of one kind share the width. The largest text needs a line for each.
    private func pair(@ViewBuilder _ two: () -> some View) -> some View {
        (textSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))) { two() }
            .environment(\.fillsWidth, true)
    }

    private func choice(_ name: String, _ count: Int?, isOn: Bool, _ toggle: @escaping () -> Void) -> some View {
        Toggle(isOn: Binding { isOn } set: { _ in toggle() }) { words(name, count) }.disabled(count == 0 && !isOn)
    }

    private func chip(_ kind: FileKind) -> some View {
        choice(kind.name(besidePairs: counts.hasPairs), counts.kinds[kind, default: 0], isOn: filter.chosen.contains(kind)) { filter.toggle(kind) }
    }

    private func words(_ name: String, _ count: Int?) -> some View {
        HStack(spacing: 6) {
            Text(name).fontWeight(.semibold)
            if let count { Text("\(count)").opacity(0.8).rolls(with: count) }
        }
        .font(.subheadline)
        .lineLimit(1).minimumScaleFactor(0.7)
        .accessibilityElement()
        .accessibilityLabel(count.map { "\(name), \($0)" } ?? name)
    }
}

private extension EnvironmentValues {
    @Entry var fillsWidth = false
}

/// A choice that stays: filled while it is on. The system's own has no fill while it is off, and is lost on glass over photos.
private struct ChipStyle: ToggleStyle {
    @Environment(\.fillsWidth) private var fillsWidth
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorSchemeContrast) private var contrast

    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            configuration.label
                .foregroundStyle(configuration.isOn ? Color.white : .primary)
                .padding(.horizontal, 16)
                .frame(maxWidth: fillsWidth ? .infinity : nil, minHeight: 44)
                .background(configuration.isOn ? Color.louppeFilledAccent : Color.primary.opacity(0.1), in: .capsule)
                .overlay { if contrast == .increased { Capsule().strokeBorder(.primary) } }
                .contentShape(.capsule)
                .pointed(.capsule)
                .opacity(isEnabled ? 1 : 0.4)
        }
        .buttonStyle(Pressed())
        .accessibilityAddTraits(configuration.isOn ? .isSelected : [])
    }
}

private struct Pressed: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View { configuration.label.opacity(configuration.isPressed || !isEnabled ? 0.5 : 1) }
}

/// As many in a line as there is room for, each as wide as its words.
private struct Wrap: Layout {
    let spacing: CGFloat

    private func places(_ width: CGFloat, _ views: Subviews) -> (frames: [CGRect], size: CGSize) {
        var frames: [CGRect] = [], x: CGFloat = 0, y: CGFloat = 0, height: CGFloat = 0, widest: CGFloat = 0
        for view in views {
            var size = view.sizeThatFits(.unspecified)
            if size.width > width { size = view.sizeThatFits(ProposedViewSize(width: width, height: nil)) }
            if x > 0, x + size.width > width { (x, y, height) = (0, y + height + spacing, 0) }
            frames.append(CGRect(x: x, y: y, width: size.width, height: size.height))
            (x, height, widest) = (x + size.width + spacing, max(height, size.height), max(widest, x + size.width))
        }
        return (frames, CGSize(width: widest, height: y + height))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { places(proposal.width ?? .infinity, subviews).size }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, frame) in zip(subviews, places(bounds.width, subviews).frames) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
        }
    }
}
