import Foundation

/// What Home showed last time, so that it stands in the first frame of the next start. It is a picture of then
/// and holds no photos: nothing is opened, deleted, imported or marked by it. A tap leads to what Photos has now.
struct HomeMemory: Codable, Equatable, Sendable {
    /// A trip as its card on Home shows it.
    struct Trip: Codable, Hashable, Identifiable, Sendable {
        /// That of its `Source`.
        var id: String
        var title: String
        var dates: String
        /// When its first and its last photo were taken.
        var start: Date
        var end: Date
        /// Photos and videos.
        var photos: Int
        /// The photos whose pictures stand side by side, at most three.
        var covers: [String]
    }

    /// An album or a media type.
    struct Album: Codable, Hashable, Identifiable, Sendable {
        var id: String
        var title: String
        var count: Int
        var cover: String?
        var end: Date?
        var symbol: String?
        var canAdd = false
    }

    /// Another number makes an older file count as none. Raise it when a build writes titles, dates or fields in
    /// another way: the build itself drops nothing, or every update would open with nothing remembered.
    static let version = 1

    var version = HomeMemory.version
    /// The language, region and time zone that the names and dates were written in.
    var words = HomeMemory.words
    var trips: [Trip] = []
    var albums: [Album] = []
    var types: [Album] = []
    /// When the newest photo was taken that is no screenshot, for the days that Dates offers.
    var newest: Date?
    /// How many photos of each of these trips and albums were marked Yes.
    var picks: [String: Int] = [:]
    /// Photos had more trips or albums than these. Nil when that was not known yet.
    var hasMoreTrips: Bool?
    var hasMoreAlbums: Bool?

    /// How many the page is laid out for: one more than are kept when there were others, or may have been.
    var tripRoom: Int { trips.count + (hasMoreTrips ?? (trips.count >= HomeCount.mostTrips) ? 1 : 0) }
    var albumRoom: Int { albums.count + (hasMoreAlbums ?? (albums.count >= HomeCount.mostAlbums) ? 1 : 0) }
}

extension HomeMemory.Trip {
    init(_ source: Source) {
        var days = DateInterval(start: source.photos.first?.date ?? .distantPast, end: source.photos.last?.date ?? .distantPast)
        if case .trip(let known) = source.kind { days = known }
        self.init(id: source.id, title: source.title, dates: source.dates, start: days.start, end: days.end, photos: source.photos.count,
                  covers: LouppeModel.covers(source.photos).map(\.id))
    }

    /// The trip that Photos has now in the place of this one. Nil when it is gone.
    func now(among trips: [Source], isWhole: Bool) -> Source? {
        LouppeModel.trip(id, DateInterval(start: start, end: max(start, end)), among: trips, isWhole: isWhole)
    }
}

extension HomeMemory.Album {
    init(_ album: PhotoLibrary.Album) {
        self.init(id: album.id, title: album.title, count: album.count, cover: album.cover, end: album.end, symbol: album.symbol, canAdd: album.canAdd)
    }

    /// For Home to draw and to open by its identifier, equal to what Photos says when nothing has changed.
    /// The list that picks are added to is never made of these.
    var album: PhotoLibrary.Album {
        PhotoLibrary.Album(id: id, title: title, count: count, cover: cover, canAdd: canAdd, end: end, symbol: symbol)
    }
}

extension HomeMemory {
    /// In Caches, which iOS may empty and leaves out of backups.
    private static var url: URL { URL.cachesDirectory.appending(path: "home.json") }

    /// Titles and dates are kept as text, so one from another language, region or time zone is dropped.
    static var words: String { [Locale.preferredLanguages.first ?? "", Locale.current.identifier, TimeZone.current.identifier, DayWords.pattern].joined(separator: " ") }

    /// Tests start without one and leave none.
    static var isKept: Bool {
        #if DEBUG
        ProcessInfo.processInfo.environment["POCKET_STORE"] == nil
        #else
        true
        #endif
    }

    /// Last time's Home, read on the main thread before the first frame: a few thousand bytes. A file that
    /// cannot be read at this moment is left alone. One that was read and makes no sense is deleted, and Home
    /// loads as on a first open.
    static func read() -> HomeMemory? {
        guard isKept, let data = try? Data(contentsOf: url), !data.isEmpty else { return nil }
        let memory = try? JSONDecoder().decode(HomeMemory.self, from: data)
        guard let memory, memory.version == version, memory.words == words else {
            // In another language or time zone the names are out of date, but there are as many as before.
            if let memory, memory.version == version { disk.lock.withLock { disk.shape = Shape(trips: memory.tripRoom, albums: memory.albumRoom, types: memory.types.count) } }
            forget()
            return nil
        }
        return memory
    }

    /// How many trips, albums and media types Home had, when that is all that is left of last time: the page
    /// is laid out for them, and shows shapes until Photos has been read.
    struct Shape: Sendable { var trips: Int, albums: Int, types: Int }

    static var shape: Shape? { disk.lock.withLock { disk.shape } }

    /// Writing happens away from the main thread and deleting on it. Each has a number, and a write that was
    /// ordered before something later was done is dropped, so that a deleted file stays deleted.
    private final class Disk: @unchecked Sendable {
        let lock = NSLock()
        var orders = 0, done = 0
        var shape: Shape?
    }

    private static let disk = Disk()

    static func order() -> Int { disk.lock.withLock { disk.orders += 1; return disk.orders } }

    static func forget() {
        guard isKept else { return }
        disk.lock.withLock {
            disk.orders += 1
            disk.done = disk.orders
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// Away from the main thread. A memory that could not be written must not leave an older one in its place.
    nonisolated func write(_ order: Int) {
        guard Self.isKept else { return }
        Self.disk.lock.withLock {
            guard order > Self.disk.done else { return }
            Self.disk.done = order
            do {
                var url = Self.url
                try JSONEncoder().encode(self).write(to: url, options: .atomic)
                // Caches are left out of backups anyway. The mark is set again, as each write makes a new file.
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                try url.setResourceValues(values)
            } catch {
                try? FileManager.default.removeItem(at: Self.url)
            }
        }
    }
}
