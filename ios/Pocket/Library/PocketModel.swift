import Observation
import Photos
import SwiftUI

/// A set of photos to choose from.
struct Source: Identifiable, Hashable, Sendable {
    enum Kind: Hashable, Sendable { case trip, album(String), dates(DateInterval) }
    let id: String
    let kind: Kind
    let title: String
    let dates: String
    let photos: [Photo]

    static func == (a: Source, b: Source) -> Bool { a.id == b.id && a.photos.count == b.photos.count }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

@MainActor @Observable
final class PocketModel {
    enum Access { case unknown, denied, limited, full }

    private(set) var access: Access = .unknown
    private(set) var isLoaded = false
    private(set) var photos: [Photo] = []
    private(set) var trips: [Source] = []
    private(set) var albums: [PhotoLibrary.Album] = []
    private(set) var decisions = Decisions()
    /// Shown once as an alert.
    var problem: String?

    @ObservationIgnored private let file: DecisionFile
    @ObservationIgnored private var saving: Task<Void, Never>?
    @ObservationIgnored private var observer: LibraryObserver?
    @ObservationIgnored private var reload: Task<Void, Never>?
    @ObservationIgnored private var reading: Task<Void, Never>?

    init(file: DecisionFile = .standard) {
        self.file = file
        do { decisions = try file.load() } catch {
            problem = "Your earlier picks could not be read. The file was set aside, and you are starting fresh."
        }
        readAccess()
    }

    // MARK: Access

    private func readAccess() {
        access = switch PHPhotoLibrary.authorizationStatus(for: .readWrite) {
        case .authorized: .full
        case .limited: .limited
        case .notDetermined: .unknown
        default: .denied
        }
    }

    func askForAccess() async {
        _ = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        readAccess()
        await load()
    }

    /// Access may have changed in Settings while the app was away.
    func cameBack() async {
        let before = access
        readAccess()
        if access != before { await load() }
    }

    // MARK: Library

    func load() async {
        guard access == .full || access == .limited else { return }
        if observer == nil {
            observer = LibraryObserver { [weak self] in Task { @MainActor in self?.libraryChanged() } }
        }
        let limited = access == .limited
        let (photos, trips, albums) = await Task.detached(priority: .userInitiated) {
            let photos = PhotoLibrary.allPhotos()
            let trips = TripFinder().trips(in: photos.filter { !$0.isScreenshot }).map { Self.source(for: $0, among: photos) }
            return (photos, trips, limited ? [] : PhotoLibrary.albums())
        }.value
        (self.photos, self.trips, self.albums) = (photos, trips, albums)
        isLoaded = true
        await ImageLoader.shared.prepare(trips.flatMap { Self.covers($0.photos).map(\.id) } + albums.compactMap(\.cover))
        readAhead()
    }

    private func libraryChanged() {
        reload?.cancel()
        reload = Task {
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            await load()
        }
    }

    /// The newest trip is the likeliest choice, so it is read before anyone opens it.
    private func readAhead() {
        guard let trip = trips.first, reading == nil else { return }
        reading = Task(priority: .utility) { await Analyzer.shared.read(trip.photos) { _ in } }
    }

    func stopReadingAhead() { reading?.cancel() }

    /// The trip's days with everything in them, so that screenshots are counted as hidden rather than lost.
    nonisolated private static func source(for trip: Trip, among photos: [Photo]) -> Source {
        let days = (trip.start...trip.end)
        let dates = days.lowerBound..<days.upperBound
        return Source(id: "trip-" + trip.id, kind: .trip, title: PlaceNames.bundled.title(for: trip.places) ?? dates.formatted(.interval.day().month(.wide)),
                      dates: format(dates), photos: photos.filter { days.contains($0.date) })
    }

    nonisolated static func format(_ dates: Range<Date>) -> String {
        dates.formatted(.interval.day().month(.wide).year())
    }

    func source(for album: PhotoLibrary.Album) async -> Source {
        let photos = await Task.detached { PhotoLibrary.photos(inAlbum: album.id) }.value
        let dates = photos.isEmpty ? "" : Self.format(photos[0].date..<max(photos[0].date, photos[photos.count - 1].date))
        return Source(id: "album-" + album.id, kind: .album(album.id), title: album.title, dates: dates, photos: photos)
    }

    func source(from start: Date, to end: Date) -> Source {
        let calendar = Calendar.current
        let first = calendar.startOfDay(for: min(start, end))
        let last = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: max(start, end))) ?? end
        let interval = DateInterval(start: first, end: last)
        let title = (first..<max(start, end)).formatted(.interval.day().month(.wide))
        return Source(id: "dates-\(first.timeIntervalSince1970)-\(last.timeIntervalSince1970)", kind: .dates(interval), title: title, dates: "",
                      photos: photos.filter { $0.date >= first && $0.date < last })
    }

    /// Four photos spread over the trip, starting well inside it: first frames are often of a departure hall.
    nonisolated static func covers(_ photos: [Photo]) -> [Photo] {
        let real = photos.filter { !$0.isScreenshot }
        guard real.count > 4 else { return real }
        return (0..<4).map { real[(real.count * (2 * $0 + 1)) / 8] }
    }

    // MARK: Decisions

    func change(_ body: (inout Decisions) -> Void) {
        let before = decisions
        body(&decisions)
        guard decisions != before else { return }
        let current = decisions, previous = saving, file = file
        saving = Task {
            await previous?.value
            do { try await file.save(current) } catch {
                problem = "Your picks could not be saved: \(error.localizedDescription)"
            }
        }
    }

    /// The picks of one source, in post order.
    func picks(in source: Source) -> [String] {
        let ids = Set(source.photos.map(\.id))
        return decisions.order.filter(ids.contains)
    }
}
