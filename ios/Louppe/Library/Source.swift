import Foundation

/// A set of photos to choose from.
struct Source: Identifiable, Hashable, Sendable {
    enum Kind: Hashable, Codable, Sendable { case trip(DateInterval), album(String), dates(DateInterval), card(String) }
    let id: String
    let kind: Kind
    let title: String
    let dates: String
    let photos: [Photo]
    /// Each file of a shot on a card is a photo of its own.
    var isSeparate = false
    /// Where most photos of a trip were taken, if any of them says so.
    var place: Coordinate?

    /// The session of the card these are on.
    var card: String? { if case .card(let id) = kind { id } else { nil } }

    static func == (a: Source, b: Source) -> Bool { a.id == b.id && a.photos.count == b.photos.count && a.isSeparate == b.isSeparate }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

/// What can be opened: trips, albums and days, each with the photos it has now.
extension LouppeModel {
    /// The trip's days with everything in them, so that screenshots are counted as hidden rather than lost.
    nonisolated static func source(for trip: Trip, among photos: [Photo]) -> Source {
        let interval = DateInterval(start: trip.start, end: trip.end)
        let photos = PlaceNames.bundled.zoned(Self.photos(photos, from: interval.start, through: interval.end))
        let days = photos[0].date..<photos[photos.count - 1].date, zone = photos[0].zone ?? .current
        // Without a place the days are the name, and the year is all that is left to say.
        let name = PlaceNames.bundled.title(for: trip.places)
        return Source(id: "trip-" + trip.id, kind: .trip(interval), title: name ?? Self.name(of: days, in: zone),
                      dates: name == nil ? trip.start.formatted(.dateTime.year()) : format(days, in: zone), photos: photos, place: trip.places.first)
    }

    /// Those of all photos, which stand by date, that were taken in this time. Found by halving, as there may be
    /// a hundred thousand of them and a hundred trips.
    nonisolated static func photos(_ all: [Photo], from start: Date, through end: Date, isHalfOpen: Bool = false) -> [Photo] {
        func first(_ isPast: (Date) -> Bool) -> Int {
            var low = 0, high = all.count
            while low < high {
                let middle = (low + high) / 2
                if isPast(all[middle].date) { high = middle } else { low = middle + 1 }
            }
            return low
        }
        let from = first { $0 >= start }
        return Array(all[from..<max(from, first { isHalfOpen ? $0 >= end : $0 > end })])
    }

    /// Days as a name, for a trip without a place and for an album from a card.
    nonisolated static func name(of days: Range<Date>, in zone: TimeZone) -> String { DayWords.name(days, in: zone) }

    nonisolated static func format(_ dates: Range<Date>, in zone: TimeZone = .current) -> String { DayWords.write(dates, in: zone) }

    func source(for album: PhotoLibrary.Album) async -> Source { await Self.source(album: album.id, title: album.title) }

    nonisolated private static func source(album id: String, title: String) async -> Source {
        let photos = PlaceNames.bundled.zoned(PhotoLibrary.photos(inAlbum: id))
        let dates = photos.isEmpty ? "" : format(photos[0].date..<max(photos[0].date, photos[photos.count - 1].date), in: photos[0].zone ?? .current)
        return Source(id: "album-" + id, kind: .album(id), title: title, dates: dates, photos: photos)
    }

    /// Whole days, from the first moment of one to the end of the other.
    private static func days(from start: Date, to end: Date) -> DateInterval {
        let calendar = Calendar.current, last = calendar.startOfDay(for: max(start, end))
        return DateInterval(start: calendar.startOfDay(for: min(start, end)), end: calendar.date(byAdding: .day, value: 1, to: last) ?? end)
    }

    /// Today is the last of the days.
    private static func first(ofLast days: Int, now: Date) -> Date { Calendar.current.date(byAdding: .day, value: 1 - days, to: now) ?? now }

    func source(ofLast days: Int, now: Date = .now) -> Source { source(from: Self.first(ofLast: days, now: now), to: now) }

    /// What the grid of the last days is called, before there are photos to open it with.
    func title(ofLast days: Int, now: Date = .now) -> String { Self.title(from: Self.first(ofLast: days, now: now), to: now) }

    private static func title(from start: Date, to end: Date) -> String {
        DayWords.name(days(from: start, to: end).start..<max(start, end))
    }

    /// Screenshots do not count, because the grid hides them.
    func hasPhotos(inLast days: Int, now: Date = .now) -> Bool {
        let days = Self.days(from: Self.first(ofLast: days, now: now), to: now)
        // Until the photos are read, the newest one of last time answers.
        guard isLoaded else { return remembered?.newest.map { $0 >= days.start && $0 < days.end } ?? false }
        for photo in photos.reversed() where photo.date < days.end {
            if photo.date < days.start { return false }
            if !photo.isScreenshot { return true }
        }
        return false
    }

    func source(from start: Date, to end: Date) -> Source {
        let interval = Self.days(from: start, to: end), first = interval.start, last = interval.end
        return Source(id: "dates-\(first.timeIntervalSince1970)-\(last.timeIntervalSince1970)", kind: .dates(interval), title: Self.title(from: start, to: end), dates: "",
                      photos: PlaceNames.bundled.zoned(Self.photos(photos, from: first, through: last, isHalfOpen: true)))
    }

    /// The source as Photos has it now.
    func current(_ source: Source) async -> Source {
        switch source.kind {
        case .card(let id): return cards.session(id)?.source ?? source
        case .album(let id): return await Self.source(album: id, title: source.title)
        case .trip(let days), .dates(let days):
            let photos = photos
            let isHalfOpen = if case .dates = source.kind { true } else { false }
            let now = await Task.detached {
                PlaceNames.bundled.zoned(Self.photos(photos, from: days.start, through: days.end, isHalfOpen: isHalfOpen))
            }.value
            return Source(id: source.id, kind: source.kind, title: source.title, dates: source.dates, photos: now)
        }
    }

    /// What was open when iOS closed the app, as Photos has it now. Nil when it is gone, and for a trip that
    /// got or lost photos meanwhile until every photo is read.
    func find(_ was: Whereabouts) async -> Source? {
        if case .trip(let days) = was.kind { return Self.trip(was.id, days, among: trips, isWhole: isWhole) }
        if case .dates(let days) = was.kind, !knows(since: days.start) { return nil }
        let found = await current(Source(id: was.id, kind: was.kind, title: was.title, dates: "", photos: []))
        return found.photos.isEmpty ? nil : found
    }

    /// The trip that stands now where one was before: the same one, or, once every photo is read, the one that
    /// holds the most of its time and at least half of it. Trips merge and split as photos come and go, and the
    /// place one had in a list says nothing.
    nonisolated static func trip(_ id: String, _ days: DateInterval, among trips: [Source], isWhole: Bool) -> Source? {
        if let same = trips.first(where: { $0.id == id }) { return same }
        guard isWhole else { return nil }
        let near = trips.compactMap { trip -> (trip: Source, shared: TimeInterval)? in
            guard case .trip(let now) = trip.kind, let shared = now.intersection(with: days)?.duration, shared > 0, shared * 2 >= days.duration else { return nil }
            return (trip, shared)
        }
        return near.max { $0.shared < $1.shared }?.trip
    }

    /// Three photos spread over the trip, starting well inside it: first frames are often of a departure hall.
    nonisolated static func covers(_ photos: [Photo]) -> [Photo] {
        let real = photos.filter { !$0.isScreenshot }
        guard real.count > 3 else { return real }
        return (0..<3).map { real[(real.count * (2 * $0 + 1)) / 6] }
    }
}
