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

    /// The rows that so many fill.
    static func rows(_ count: Int, _ columns: Int) -> Int { (count + columns - 1) / columns }

    /// What Home is laid out for when nothing says how many there are: the most albums it shows, and a usual number of media types.
    static let mostAlbums = 12
    static let usualTypes = 6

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

/// The last days, counted from today, and the way to all others.
struct DatesRow: View {
    @Environment(LouppeModel.self) private var model
    @Environment(\.scenePhase) private var phase
    /// So many days, counted back from this moment.
    let open: (Int, Date) -> Void
    let show: (Source) -> Void
    /// Opens the calendar.
    let choose: () -> Void
    @State private var now = Date.now

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { lastDays(padding: 14); DaysInLine(open: show); calendar(14) }
            // The next three are for iPhones 440, 402 and 375 points wide.
            HStack(spacing: 8) { buttons(padding: 14) }
            HStack(spacing: 6) { buttons(padding: 12) }
            HStack(spacing: 6) { buttons(padding: 8) }
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) { day("Today", 1, 14); day("Last 3 Days", 3, 14) }
                HStack(spacing: 8) { day("Last 5 Days", 5, 14); calendar(14) }
            }
            VStack(alignment: .leading, spacing: 8) { buttons(padding: 16) }
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility3)
        // The app may stay open over midnight, or come back on another day or in another time zone.
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: DispatchQueue.main)) { _ in now = .now }
        .onChange(of: phase) { _, new in if new == .active { now = .now } }
    }

    @ViewBuilder private func lastDays(padding: CGFloat) -> some View {
        day("Today", 1, padding)
        day("Last 3 Days", 3, padding)
        day("Last 5 Days", 5, padding)
    }

    @ViewBuilder private func buttons(padding: CGFloat) -> some View {
        lastDays(padding: padding)
        calendar(padding)
    }

    private func day(_ title: String, _ days: Int, _ padding: CGFloat) -> some View {
        let show = { open(days, now) }, hasPhotos = model.hasPhotos(inLast: days, now: now)
        return Button(title, action: show)
            .buttonStyle(HomeButton(padding: padding)).disabled(!hasPhotos).reached(isOn: hasPhotos, open: show)
    }

    private func calendar(_ padding: CGFloat) -> some View {
        Button("Calendar", systemImage: "calendar", action: choose).labelStyle(.iconOnly).buttonStyle(HomeButton(padding: padding)).reached(open: choose)
    }
}

/// The media types of Photos, as buttons in columns of the same width.
struct MediaTypes: View {
    @Environment(LouppeModel.self) private var model
    let columns: Int
    /// Shapes for those that Photos has not named yet.
    var awaited = 0
    /// The places that are kept, filled or not. Nil: as many as there are media types.
    var room: Int?
    let open: (Source) -> Void
    @State private var opening = AlbumOpening()

    var body: some View {
        let types = model.mediaTypes.prefix(room ?? .max)
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: columns), spacing: 8) {
            ForEach(types) { type in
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
            ForEach(types.count..<max(types.count, types.count + awaited, room ?? 0), id: \.self) { place in
                // As tall as a button, whatever the size of the text.
                Text("A").font(.subheadline).padding(.vertical, 6).frame(maxWidth: .infinity, minHeight: 44).hidden()
                    .background { if place < types.count + awaited { Capsule().fill(Color(uiColor: .secondarySystemFill)) } }
                    .accessibilityHidden(true)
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
    /// Shapes for trips that Photos has not named yet.
    var awaited = 0
    /// The rows that are kept, filled or not.
    var rows = 0
    /// A finger is down on one.
    var touch: (HomeMemory.Trip) -> Void = { _ in }
    let open: (HomeMemory.Trip) -> Void

    var body: some View {
        let picks = model.homePicks, drawn = trips.count + awaited, places = max(drawn, rows * columns)
        // Not a lazy grid. With one above the albums, the way back from an album moves Home by a few rows.
        Grid(alignment: .topLeading, horizontalSpacing: 20, verticalSpacing: 6) {
            ForEach(Array(stride(from: 0, to: places, by: columns)), id: \.self) { first in
                GridRow {
                    ForEach(trips[min(first, trips.count)..<min(first + columns, trips.count)]) { trip in
                        Button { open(trip) } label: { TripCard(trip: trip, picks: picks[trip.id] ?? 0) }
                            .buttonStyle(ReadsAhead { touch(trip) })
                            .reached { open(trip) }
                    }
                    // A place without a trip is as large as one, so a row is as tall with it as without.
                    ForEach(min(max(first, trips.count), first + columns)..<min(first + columns, places), id: \.self) { place in
                        TripPlace { if place < drawn { RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(uiColor: .secondarySystemFill)) } } words: {
                            if place < drawn { VStack(alignment: .leading, spacing: 9) { HomeBar(width: 96, height: 13); HomeBar(width: 132, height: 10); HomeBar(width: 72, height: 10) } }
                        }
                        .accessibilityHidden(true)
                    }
                    // A last row that is not full keeps the width of the columns.
                    ForEach(min(columns, places - first)..<columns, id: \.self) { _ in Color.clear.frame(maxWidth: .infinity, maxHeight: 0) }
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

/// A line of a shape that stands for words.
struct HomeBar: View {
    let width: CGFloat
    let height: CGFloat
    var body: some View { RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Color(uiColor: .secondarySystemFill)).frame(width: width, height: height) }
}

/// The room of a trip: three pictures wide, and as tall as two lines of name, the dates and the counts, whatever it
/// holds. So a trip stands where its shape stood, and a longer name or a missing picture moves nothing.
struct TripPlace<Pictures: View, Words: View>: View {
    @Environment(\.dynamicTypeSize) private var textSize
    @ViewBuilder let pictures: Pictures
    @ViewBuilder let words: Words

    var body: some View {
        // Large text needs the whole width, and a second line for the dates.
        let isLarge = textSize.isAccessibilitySize
        let layout = isLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 12))
        layout {
            Color.clear.frame(width: (isLarge ? 84 : 56) * 3 + 4, height: isLarge ? 112 : 76).overlay(alignment: .leading) { pictures }
            // Never seen. It only measures the lines, with the 2 points between them.
            Text("\(Text("A\nA\n").font(.headline))\(Text(isLarge ? "A\nA\nA" : "A\nA").font(.subheadline))").padding(.vertical, 2).hidden()
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: isLarge ? .topLeading : .leading) { words }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Three pictures of a trip, and beside them its name, dates and counts.
struct TripCard: View {
    @Environment(\.dynamicTypeSize) private var textSize
    let trip: HomeMemory.Trip
    let picks: Int

    init(trip: HomeMemory.Trip, picks: Int) { (self.trip, self.picks) = (trip, picks) }
    init(source: Source, picks: Int) { self.init(trip: HomeMemory.Trip(source), picks: picks) }

    var body: some View {
        let isLarge = textSize.isAccessibilitySize, count = CardWords.count(trip.photos)
        TripPlace {
            HStack(spacing: 2) {
                // By the photo's own name, so that a picture stays when Photos confirms what was remembered.
                ForEach(trip.covers, id: \.self) { id in
                    LibraryImage(id: id, size: .tile(300), cover: .trip).frame(width: isLarge ? 84 : 56, height: isLarge ? 112 : 76)
                }
            }
            .clipShape(.rect(cornerRadius: 12, style: .continuous))
        } words: {
            // Four lines have room. Dates that need two give one up to a name that needs two.
            if isLarge { words(count, dates: 2) } else { ViewThatFits(in: .vertical) { words(count, dates: 2); words(count, dates: 1) } }
        }
        .contentShape(.rect)
        .pointed(.rect(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(trip.title), \(trip.dates), \(count)" + (picks > 0 ? ", \(picks) marked Yes" : ""))
        .accessibilityIdentifier("trip")
    }

    private func words(_ count: String, dates lines: Int) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(trip.title).font(.headline).lineLimit(2)
            Text(trip.dates).font(.subheadline).foregroundStyle(Color.quiet).lineLimit(lines).minimumScaleFactor(lines == 1 ? 0.8 : 1)
            HStack(spacing: 8) {
                Text(count).lineLimit(1).foregroundStyle(Color.quiet)
                if picks > 0 { Text("\(picks) Yes").foregroundStyle(Color.yes).lineLimit(1) }
            }
            .font(.subheadline).monospacedDigit()
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}
