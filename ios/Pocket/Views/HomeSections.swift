import SwiftUI

/// How much of a section Home shows before it is unrolled: about five trips and ten albums, in full rows.
enum HomeCount {
    static func trips(of all: Int, columns: Int) -> Int { test ?? shown(about: 5, of: all, columns: columns) }
    static func albums(of all: Int, columns: Int) -> Int { test ?? shown(about: 10, of: all, columns: columns) }

    /// The full rows closest to the number, and everything when they have room for it.
    static func shown(about number: Int, of all: Int, columns: Int) -> Int {
        let rows = max(1, (Double(number) / Double(columns)).rounded())
        return min(all, Int(rows) * columns)
    }

    static func columns(in width: CGFloat, atLeast least: CGFloat, spacing: CGFloat) -> Int {
        max(1, Int((width + spacing) / (least + spacing)))
    }

    private static var test: Int? {
        #if DEBUG
        ProcessInfo.processInfo.environment["POCKET_FEW"].flatMap { Int($0) }
        #else
        nil
        #endif
    }
}

/// The page fades out under the clock, by the effect iOS has for the edge of a list.
struct TopFade: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 27, *) {
            content.scrollEdgeEffectStyle(.soft, for: .top)
        } else {
            // iOS 26 leaves the effect out unless a bar holds something, and one blank point is enough.
            content.safeAreaBar(edge: .top, spacing: 0) { Text(" ").font(.system(size: 1)).accessibilityHidden(true) }
                .scrollEdgeEffectStyle(.soft, for: .top)
        }
    }
}

/// The last days, counted from today, and the way to any others.
struct DatesRow: View {
    @Environment(PocketModel.self) private var model
    @Environment(\.scenePhase) private var phase
    let open: (Source) -> Void
    let choose: () -> Void
    @State private var now = Date.now

    var body: some View {
        // The second is for an iPhone 375 points wide.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) { buttons(padding: 12) }
            HStack(spacing: 6) { buttons(padding: 8) }
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) { day("Today", 1, 14); day("Last 3 Days", 3, 14) }
                HStack(spacing: 8) { day("Last 5 Days", 5, 14); custom(14) }
            }
            VStack(alignment: .leading, spacing: 8) { buttons(padding: 16) }
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility3)
        // The app may stay open over midnight, or come back on another day or in another time zone.
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: DispatchQueue.main)) { _ in now = .now }
        .onChange(of: phase) { _, new in if new == .active { now = .now } }
    }

    @ViewBuilder private func buttons(padding: CGFloat) -> some View {
        day("Today", 1, padding)
        day("Last 3 Days", 3, padding)
        day("Last 5 Days", 5, padding)
        custom(padding)
    }

    private func day(_ title: String, _ days: Int, _ padding: CGFloat) -> some View {
        Button(title) { open(model.source(ofLast: days, now: now)) }
            .buttonStyle(DayButton(padding: padding)).disabled(!model.hasPhotos(inLast: days, now: now))
    }

    private func custom(_ padding: CGFloat) -> some View {
        Button("Custom", action: choose).buttonStyle(DayButton(padding: padding))
    }
}

/// Glass like the buttons of iOS, which are too wide for four in a line.
private struct DayButton: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    let padding: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline).lineLimit(1).fixedSize()
            .foregroundStyle(isEnabled ? AnyShapeStyle(Color.louppeAccent) : AnyShapeStyle(.tertiary))
            .padding(.horizontal, padding).padding(.vertical, 6).frame(minHeight: 44)
            .glassEffect(.regular.interactive(isEnabled), in: .rect(cornerRadius: 14, style: .continuous))
            .contentShape(.rect)
    }
}

/// Unrolls the rest of a section where it stands, and takes it back.
struct UnrollLine: View {
    let name: String
    let count: Int
    @Binding var isUnrolled: Bool
    let page: ScrollViewProxy

    var body: some View {
        let words = isUnrolled ? "Show Fewer" : "Show All \(count)"
        Button {
            guard isUnrolled else { isUnrolled = true; return }
            // First back to where the section begins, and then what stood above the line goes. In one
            // step iOS forgets the scroll, and the page is left blank, far below its end.
            page.scrollTo(name, anchor: .top)
            Task { isUnrolled = false }
        } label: {
            Text(words).font(.subheadline).foregroundStyle(Color.quiet)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(words) \(name)")
        .accessibilityIdentifier("unroll \(name)")
    }
}

/// Three pictures of a trip, and beside them its name, dates and counts.
struct TripCard: View {
    @Environment(\.dynamicTypeSize) private var textSize
    let source: Source
    let picks: Int

    var body: some View {
        // Large text needs the whole width.
        let isLarge = textSize.isAccessibilitySize
        let layout = isLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 12))
        layout {
            HStack(spacing: 2) {
                ForEach(PocketModel.covers(source.photos)) { LibraryImage(id: $0.id, size: .tile(300)).frame(width: isLarge ? 84 : 56, height: isLarge ? 112 : 76) }
            }
            .clipShape(.rect(cornerRadius: 12, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(source.title).font(.headline).lineLimit(isLarge ? nil : 2)
                Text(source.dates).font(.subheadline).foregroundStyle(Color.quiet)
                HStack(spacing: 8) {
                    Text(source.photos.count == 1 ? "1 photo" : "\(source.photos.count) photos").foregroundStyle(Color.quiet)
                    if picks > 0 { Text("\(picks) Yes").foregroundStyle(Color.yes) }
                }
                .font(.subheadline).monospacedDigit()
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(source.title), \(source.dates), \(source.photos.count) \(source.photos.count == 1 ? "photo" : "photos")" + (picks > 0 ? ", \(picks) marked Yes" : ""))
        .accessibilityIdentifier("trip")
    }
}
