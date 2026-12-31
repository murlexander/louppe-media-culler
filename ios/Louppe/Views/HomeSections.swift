import SwiftUI

/// How much of a section Home shows: about five trips and ten albums, in full rows.
enum HomeCount {
    /// Three rows of two or two of three.
    static let mostTrips = 6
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
    @Environment(LouppeModel.self) private var model
    @Environment(\.scenePhase) private var phase
    /// So many days, counted back from this moment.
    let open: (Int, Date) -> Void
    let choose: () -> Void
    @State private var now = Date.now

    var body: some View {
        // The first three are for iPhones 440, 402 and 375 points wide.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { buttons(padding: 14) }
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
        let show = { open(days, now) }, hasPhotos = model.hasPhotos(inLast: days, now: now)
        return Button(title, action: show)
            .buttonStyle(HomeButton(padding: padding)).disabled(!hasPhotos).reached(isOn: hasPhotos, open: show)
    }

    private func custom(_ padding: CGFloat) -> some View {
        Button("Custom", action: choose).buttonStyle(HomeButton(padding: padding)).reached(open: choose)
    }
}

/// The media types of Photos, as buttons in columns of the same width.
struct MediaTypes: View {
    @Environment(LouppeModel.self) private var model
    let columns: Int
    let open: (Source) -> Void
    @State private var opening = AlbumOpening()

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: columns), spacing: 8) {
            ForEach(model.mediaTypes) { type in
                Button { opening.show(type, in: model, then: open) } label: {
                    HStack(spacing: 8) {
                        Image(systemName: type.symbol ?? "photo").frame(minWidth: 22)
                        Text(type.title).minimumScaleFactor(0.7)
                        Spacer(minLength: 4)
                        // In the place of the number, which keeps its room.
                        Text("\(type.count)").foregroundStyle(Color.quiet).monospacedDigit().layoutPriority(1).opacity(opening.slow == type.id ? 0 : 1)
                            .overlay(alignment: .trailing) { if opening.slow == type.id { ProgressView().controlSize(.small) } }
                            .moves(with: opening.slow)
                    }
                }
                .buttonStyle(HomeButton(padding: 14, fills: true))
                .reached { opening.show(type, in: model, then: open) }
                .accessibilityLabel("\(type.title), \(type.words)").accessibilityIdentifier("media type")
            }
        }
        .onDisappear { opening.cancel() }
    }
}

/// Round glass like the buttons of iOS, which are too wide for four in a line.
struct HomeButton: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    var padding: CGFloat = 16
    var height: CGFloat = 44
    var color = Color.louppeAccent
    /// Two lines where one would leave the screen.
    var wraps = false
    /// As wide as its column.
    var fills = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline).lineLimit(wraps ? 2 : 1).fixedSize(horizontal: !wraps && !fills, vertical: true)
            .foregroundStyle(isEnabled ? AnyShapeStyle(color) : AnyShapeStyle(.tertiary))
            .padding(.horizontal, padding).padding(.vertical, 6).frame(maxWidth: fills ? .infinity : nil, minHeight: height)
            .glassEffect(.regular.interactive(isEnabled), in: .capsule)
            .contentShape(.capsule)
            .pointed(.capsule, isOn: isEnabled)
    }
}

/// Looks like a plain button and tells when a finger comes down, a tenth of a second before the tap is one.
struct ReadsAhead: ButtonStyle {
    let read: () -> Void

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.75 : 1)
            .onChange(of: configuration.isPressed) { if configuration.isPressed { read() } }
    }
}

/// Trips side by side: those of Photos, or on Home those of last time until Photos has been read.
struct TripRows: View {
    @Environment(LouppeModel.self) private var model
    let trips: [HomeMemory.Trip]
    let columns: Int
    /// A finger is down on one.
    var touch: (HomeMemory.Trip) -> Void = { _ in }
    let open: (HomeMemory.Trip) -> Void

    var body: some View {
        let picks = model.homePicks
        // Not a lazy grid. With one above the albums, the way back from an album moves Home by a few rows.
        Grid(alignment: .topLeading, horizontalSpacing: 20, verticalSpacing: 14) {
            ForEach(Array(stride(from: 0, to: trips.count, by: columns)), id: \.self) { first in
                GridRow {
                    ForEach(trips[first..<min(first + columns, trips.count)]) { trip in
                        Button { open(trip) } label: { TripCard(trip: trip, picks: picks[trip.id] ?? 0) }
                            .buttonStyle(ReadsAhead { touch(trip) })
                            .reached { open(trip) }
                    }
                    // A last row that is not full keeps the width of the columns.
                    ForEach(min(columns, trips.count - first)..<columns, id: \.self) { _ in Color.clear.frame(maxWidth: .infinity, maxHeight: 0) }
                }
            }
        }
    }
}

extension TripRows {
    /// The trips of Photos, on the screens that show only those.
    init(trips: [Source], columns: Int, open: @escaping (Source) -> Void) {
        let found = Dictionary(trips.map { ($0.id, $0) }) { first, _ in first }
        self.init(trips: trips.map(HomeMemory.Trip.init), columns: columns, touch: { trip in
            if let photos = found[trip.id]?.photos { Task { await ImageLoader.shared.expect(photos) } }
        }, open: { trip in found[trip.id].map(open) })
    }
}

/// Three pictures of a trip, and beside them its name, dates and counts.
struct TripCard: View {
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.redactionReasons) private var redaction
    let trip: HomeMemory.Trip
    let picks: Int

    init(trip: HomeMemory.Trip, picks: Int) { (self.trip, self.picks) = (trip, picks) }
    init(source: Source, picks: Int) { self.init(trip: HomeMemory.Trip(source), picks: picks) }

    var body: some View {
        // Large text needs the whole width.
        let isLarge = textSize.isAccessibilitySize, count = CardWords.count(trip.photos - trip.videos, trip.videos)
        let layout = isLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 12))
        layout {
            HStack(spacing: 2) {
                // By the photo's own name, so that a picture stays when Photos confirms what was remembered.
                ForEach(trip.covers, id: \.self) { id in
                    Group { if redaction.contains(.placeholder) { Color(uiColor: .secondarySystemFill) } else { LibraryImage(id: id, size: .tile(300), cover: .trip) } }
                        .frame(width: isLarge ? 84 : 56, height: isLarge ? 112 : 76)
                }
            }
            .clipShape(.rect(cornerRadius: 12, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(trip.title).font(.headline).lineLimit(isLarge ? nil : 2)
                Text(trip.dates).font(.subheadline).foregroundStyle(Color.quiet)
                HStack(spacing: 8) {
                    ViewThatFits(in: .horizontal) { Text(count).lineLimit(1); Text("\(trip.photos) items").lineLimit(1) }.foregroundStyle(Color.quiet)
                    if picks > 0 { Text("\(picks) Yes").foregroundStyle(Color.yes) }
                }
                .font(.subheadline).monospacedDigit()
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
        .pointed(.rect(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(trip.title), \(trip.dates), \(count)" + (picks > 0 ? ", \(picks) marked Yes" : ""))
        .accessibilityIdentifier("trip")
    }
}

/// Stands where trips, albums and media types will be when nothing is remembered, as on the first start: plain
/// shapes of their size, still, and nothing to tap.
struct HomeBlank: View {
    enum Part { case trips, albums, types }
    let part: Part
    let columns: Int

    var body: some View {
        Group {
            switch part {
            case .trips:
                let count = HomeCount.trips(of: HomeCount.mostTrips, columns: columns)
                TripRows(trips: (0..<count).map { HomeMemory.Trip(id: "blank \($0)", title: "A place", dates: "8 June 2026", start: .distantPast, end: .distantPast, photos: 100, videos: 0, covers: ["1", "2", "3"]) },
                         columns: columns) { _ in }
            case .albums:
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top), count: columns), alignment: .leading, spacing: 16) {
                    ForEach(0..<HomeCount.albums(of: 12, columns: columns), id: \.self) { _ in
                        VStack(alignment: .leading, spacing: 6) {
                            Color(uiColor: .secondarySystemFill).aspectRatio(1, contentMode: .fit).clipShape(.rect(cornerRadius: 12, style: .continuous))
                            VStack(alignment: .leading, spacing: 2) {
                                Text("An album").font(.subheadline.weight(.semibold)).lineLimit(1)
                                Text("100").font(.footnote)
                            }
                        }
                    }
                }
            case .types:
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: columns), spacing: 8) {
                    ForEach(0..<6, id: \.self) { _ in
                        Button {} label: { HStack(spacing: 8) { Text("Media type"); Spacer(minLength: 4); Text("100") } }.buttonStyle(HomeButton(padding: 14, fills: true))
                    }
                }
            }
        }
        .redacted(reason: .placeholder)
        .disabled(true).allowsHitTesting(false).accessibilityHidden(true)
    }
}
