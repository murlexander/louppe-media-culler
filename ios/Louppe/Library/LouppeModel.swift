import Observation
import Photos
import SwiftUI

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

@MainActor @Observable
final class LouppeModel {
    enum Access { case unknown, denied, limited, full }

    private(set) var access: Access = .unknown
    /// Home can be shown.
    private(set) var isLoaded = false
    /// Nothing is missing any more. Before that, `photos` and `trips` lack the older ones.
    private(set) var isWhole = false
    private(set) var photos: [Photo] = []
    private(set) var trips: [Source] = []
    /// The trip of each photo that is in one.
    @ObservationIgnored private var tripOf: [String: String] = [:]
    /// The albums that hold photos, in their folders. Nil until they have been read once.
    private(set) var shelves: [PhotoLibrary.Shelf]?
    /// The same albums in one row: his own with the newest photos first, then all others.
    private(set) var recentAlbums: [PhotoLibrary.Album] = []
    /// Videos, Selfies and the like, those that hold something.
    private(set) var mediaTypes: [PhotoLibrary.Album] = []
    /// The albums that picks can be added to, also empty ones.
    private(set) var albums: [PhotoLibrary.Album] = []
    /// How many photos are marked Yes in each album that has been on screen.
    private(set) var albumPicks: [String: Int] = [:]
    /// The burst of each photo that belongs to one.
    @ObservationIgnored private var bursts: [String: String] = [:]
    /// Goes up when something in the library changed.
    private(set) var revision = 0
    @ObservationIgnored private let loading = OneAtATime()
    /// How often photos were deleted here. A look at the library that began before may still have them.
    @ObservationIgnored private var deletions = 0
    private(set) var decisions = Decisions()
    /// The last changes are not on disk. The app keeps trying.
    private(set) var isUnsaved = false
    /// The saved decisions cannot be read at the moment. Nothing is written until they can.
    private(set) var isWaitingForFile = true
    /// Shown once as an alert.
    var problem: String?
    let cards: CardCenter
    let sharing = Sharing()
    /// He gave a photo a Yes or No, as opposed to taking one back or importing.
    @ObservationIgnored var gaveMark: () -> Void = {}
    /// Something he asked for is finished, or he opened a camera or card.
    @ObservationIgnored var reached: (Count) -> Void = { _ in }

    @ObservationIgnored private let file: DecisionFile
    @ObservationIgnored private let pauses: [Duration]
    @ObservationIgnored private var saving: Task<Void, Never>?
    @ObservationIgnored private var isDirty = false
    @ObservationIgnored private var observer: LibraryObserver?
    @ObservationIgnored private let memory = LibraryMemory()
    @ObservationIgnored private var reload: Task<Void, Never>?
    /// The last look at the library, and whether the next one waits during an import.
    @ObservationIgnored private var looked = (at: ContinuousClock.now, deletions: 0)
    @ObservationIgnored private var isWaiting = false
    @ObservationIgnored private var reading: Task<Void, Never>?

    /// The first look at the library, from `begin` on.
    @ObservationIgnored private(set) var opening: Task<Void, Never>?

    /// `pauses` are the waits between tries when the disk refuses. The last one repeats.
    /// With `isEarly` nothing is read before `begin`: neither the marks nor the permission for Photos.
    init(file: DecisionFile = .standard, pauses: [Duration] = [.seconds(1), .seconds(3), .seconds(10), .seconds(30)], cards: CardCenter = CardCenter(importer: Importer()), isEarly: Bool = false) {
        self.file = file
        self.pauses = pauses
        self.cards = cards
        if !isEarly { read() }
        cards.importer.arrived = { [weak self] shot, asset in
            guard let self else { return false }
            // Before the file is read its mark may be unknown. The shot is then not done, and the next start carries the mark over.
            let isKnown = !isWaitingForFile
            change { $0.carry(shot, to: asset) }
            return await saved() && isKnown
        }
        cards.importer.finishedWhole = { [weak self] in self?.reached(.firstFinish) }
        sharing.finished = { [weak self] in self?.reached(.firstFinish) }
        // The same shot may lie on two cards, with another file on each.
        cards.listed = { [weak self] shots in
            guard let self else { return }
            decisions.list(shots + shots.flatMap { shot in self.cards.sessions.compactMap { $0.shots[shot.id] } })
        }
    }

    /// He has opened the app, and everything can be read. Until then `isWaitingForFile` is true, so nothing is written over
    /// marks that have not been read. Asked again, it does nothing.
    func begin() {
        guard opening == nil else { return }
        read()
        cards.recall()
        opening = Task.immediate { await load() }
    }

    /// The marks come first, before anything can change or delete by them.
    private func read() {
        // Read twice, the file would bring back a mark that he has taken away in between.
        if isWaitingForFile { do {
            let loaded = try file.load()
            isWaitingForFile = false
            take(loaded)
        } catch {
            problem = "Your earlier marks can’t be read right now. Louppe keeps trying, and what you mark meanwhile is added to them."
            save()
        } }
        readAccess()
    }

    private func take(_ loaded: DecisionFile.Loaded) {
        if decisions.isUntouched { decisions.adopt(loaded.decisions) } else { decisions.adopt(loaded.decisions); isDirty = true }
        switch loaded.state {
        case .good: return
        case .partial(let count): problem = count == 1 ? "One mark could not be read. All the others are here." : "\(count) marks could not be read. All the others are here."
        case .restored: problem = "The saved marks were damaged. They have been restored from the second copy."
        case .lost: problem = "Your earlier marks were damaged and could not be restored. The damaged file is kept."
        }
        isDirty = true
        if !isWaitingForFile { save() }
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
        if access != before { memory.forget() }
        CloudState.shared.forget()
        cards.cameBack()
        if isDirty || isWaitingForFile { saving?.cancel(); saving = nil; save() }
        if access != before { await load() }
    }

    // MARK: Library

    func load() async {
        guard access == .full || access == .limited else { return }
        if observer == nil {
            observer = LibraryObserver { [weak self, memory] change in
                memory.take(change)
                Task { @MainActor in self?.libraryChanged() }
            }
        }
        // While Photos syncs, changes come faster than thousands of photos are read. Each look counts, and
        // one more follows, or Home would wait for a quiet moment.
        await loading.run { [weak self] in await self?.look() }
    }

    private func look() async {
        looked = (.now, deletions)
        let before = deletions, memory = memory, isFirst = self.shelves == nil
        // Hundreds of albums take longer than the trips, so Home opens with the few it shows.
        let first = Task.detached(priority: .userInitiated) { isFirst ? PhotoLibrary.firstAlbums(Self.firstAlbums, memory) : [] }
        let shelves = Task.detached(priority: .userInitiated) { _ = await first.value; return PhotoLibrary.shelves(memory) }
        if isFirst {
            Task {
                let first = await first.value
                await ImageLoader.shared.prepare(first.compactMap(\.cover))
                if self.shelves == nil, !first.isEmpty { recentAlbums = first }
            }
        }
        // A change to albums alone leaves the photos and trips as they are.
        var covers: [String] = []
        if !isLoaded || !memory.hasAllPhotos {
            guard let found = await lookAtPhotos(since: before) else { return }
            covers = found
        }
        CloudState.shared.forget()
        revision += 1
        // The albums do not wait for the pictures of trips further down.
        async let further: Void = ImageLoader.shared.prepare(covers)
        await take(shelves.value)
        await further
        await matchCloudNames()
        await cards.importer.refresh()
        readAhead()
    }

    /// Reads all photos, finds the trips and answers with the covers of those. Nil when photos were deleted here
    /// meanwhile: the change that Photos reports for the deletion brings the next look.
    private func lookAtPhotos(since before: Int) async -> [String]? {
        let memory = memory, isFirst = !isLoaded && access == .full
        // The list of towns is read meanwhile. The trips need it for their names.
        Task.detached(priority: .userInitiated) { _ = PlaceNames.bundled }
        let (photos, trips, tripOf, covers, bursts, look) = await Task.detached(priority: .userInitiated) {
            var isOpen = !isFirst
            let (photos, look) = PhotoLibrary.allPhotos(noting: memory) { newest in
                guard !isOpen, let (photos, trips) = Self.opening(with: newest) else { return }
                isOpen = true
                Task { @MainActor in await self.open(with: photos, trips, since: before) }
            }
            let trips = Self.trips(in: photos)
            let tripOf = Dictionary(trips.flatMap { trip in trip.photos.map { ($0.id, trip.id) } }) { first, _ in first }
            return (photos, trips, tripOf, trips.flatMap { Self.covers($0.photos).map(\.id) }, Dictionary(photos.compactMap { photo in photo.burst.map { (photo.id, $0) } }) { first, _ in first }, look)
        }.value
        await ImageLoader.shared.refresh()
        // The pictures that Home opens with, or each would be looked up while it draws.
        await ImageLoader.shared.prepare(Array(covers.prefix(Self.firstCovers)))
        guard before == deletions else { return nil }
        memory.keep(look)
        (self.photos, self.trips, self.tripOf, self.bursts) = (photos, trips, tripOf, bursts)
        (isLoaded, isWhole) = (true, true)
        return covers
    }

    nonisolated private static func trips(in photos: [Photo], isWhole: Bool = true) -> [Source] {
        TripFinder().trips(in: photos.filter { !$0.isScreenshot }, isWhole: isWhole).map { source(for: $0, among: photos) }
    }

    /// The newest photos in whole days, with their trips, once there are as many trips as Home shows. They stay as
    /// they are when the older photos have been read too, and nothing on Home moves.
    nonisolated private static func opening(with newest: [Photo]) -> (photos: [Photo], trips: [Source])? {
        guard let first = newest.first?.date, let last = newest.last?.date, last.timeIntervalSince(first) > 86400 * Double(TripFinder().homeWindow),
              let day = Calendar.current.dateInterval(of: .day, for: first) else { return nil }
        let photos = photos(newest, from: day.end, through: last), trips = trips(in: photos, isWhole: false)
        return trips.count >= HomeCount.mostTrips ? (photos, trips) : nil
    }

    /// Home opens with the newest photos, and the others follow.
    private func open(with photos: [Photo], _ trips: [Source], since before: Int) async {
        await ImageLoader.shared.prepare(trips.prefix(HomeCount.mostTrips).flatMap { Self.covers($0.photos).map(\.id) })
        guard !isLoaded, before == deletions else { return }
        tripOf = Dictionary(trips.flatMap { trip in trip.photos.map { ($0.id, trip.id) } }) { first, _ in first }
        (self.photos, self.trips) = (photos, trips)
        isLoaded = true
    }

    /// Whether all photos since this day have been read.
    func knows(since day: Date) -> Bool { isWhole || photos.first.map { Calendar.current.startOfDay(for: day) >= Calendar.current.startOfDay(for: $0.date) } == true }

    /// More than the trips that Home shows.
    private static let firstCovers = 24
    /// The most that Home shows on any screen.
    private nonisolated static let firstAlbums = 12

    private func take(_ shelves: (own: PhotoLibrary.Shelf, others: [PhotoLibrary.Shelf], types: [PhotoLibrary.Album])) async {
        let own = shelves.own.filled, others = shelves.others.compactMap(\.filled), filled = [own].compactMap { $0 } + others
        await ImageLoader.shared.prepare(filled.flatMap(\.albums).compactMap(\.cover))
        albums = PhotoLibrary.addable(shelves.own)
        if self.shelves != filled { self.shelves = filled }
        let recent = PhotoLibrary.newestFirst(own?.albums ?? []) + others.flatMap(\.albums)
        if recentAlbums != recent { recentAlbums = recent }
        if mediaTypes != shelves.types { mediaTypes = shelves.types }
    }

    /// Counts the photos marked Yes in an album that is on screen.
    func countPicks(in album: PhotoLibrary.Album) async {
        // An older pick may belong to a burst that has not been read yet. The next `revision` asks again.
        guard isWhole else { return }
        let picks = decisions.order.filter { !CardPhoto.isOnCard($0) }, bursts = bursts
        let count = picks.isEmpty ? 0 : await Task.detached(priority: .userInitiated) { PhotoLibrary.count(of: picks, bursts: bursts, inAlbum: album.id) }.value
        guard !Task.isCancelled, albumPicks[album.id] != count else { return }
        albumPicks[album.id] = count
    }

    /// Looks again once Photos has been still for a moment. Every photo of an import is a change, so meanwhile the whole
    /// library is read only now and again, at once after a deletion, and at the end.
    private func libraryChanged() {
        guard !isWaiting else { return }
        reload?.cancel()
        isWaiting = cards.importer.isRunning
        reload = Task {
            try? await Task.sleep(for: .milliseconds(600))
            while isWaiting, cards.importer.isRunning, looked.deletions == deletions, looked.at.duration(to: .now) < .seconds(10) { try? await Task.sleep(for: .milliseconds(600)) }
            guard !Task.isCancelled else { return }
            isWaiting = false
            await load()
        }
    }

    /// The newest trip is the likeliest choice, so it is read before anyone opens it: for grouping if he
    /// has that on, and else only to find what is no photo.
    private func readAhead() {
        guard let trip = trips.first, reading == nil else { return }
        let purpose = UserDefaults.standard.bool(forKey: Scan.groupingKey) ? Analyzer.Purpose.grouping : .kinds
        reading = Task(priority: .utility) { await Analyzer.shared.read(trip.photos, for: purpose) { _ in } }
    }

    func stopReadingAhead() { reading?.cancel() }

    /// The trip's days with everything in them, so that screenshots are counted as hidden rather than lost.
    nonisolated private static func source(for trip: Trip, among photos: [Photo]) -> Source {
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

    private nonisolated static func style(_ zone: TimeZone) -> Date.IntervalFormatStyle {
        var style = Date.IntervalFormatStyle()
        style.timeZone = zone
        return style
    }

    /// Days as a name, for a trip without a place and for an album from a card.
    nonisolated static func name(of days: Range<Date>, in zone: TimeZone) -> String { days.formatted(style(zone).day().month(.wide)) }

    nonisolated static func format(_ dates: Range<Date>, in zone: TimeZone = .current) -> String {
        dates.formatted(style(zone).day().month(.wide).year())
    }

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

    /// Screenshots do not count, because the grid hides them.
    func hasPhotos(inLast days: Int, now: Date = .now) -> Bool {
        let days = Self.days(from: Self.first(ofLast: days, now: now), to: now)
        for photo in photos.reversed() where photo.date < days.end {
            if photo.date < days.start { return false }
            if !photo.isScreenshot { return true }
        }
        return false
    }

    func source(from start: Date, to end: Date) -> Source {
        let interval = Self.days(from: start, to: end), first = interval.start, last = interval.end
        let title = (first..<max(start, end)).formatted(.interval.day().month(.wide))
        return Source(id: "dates-\(first.timeIntervalSince1970)-\(last.timeIntervalSince1970)", kind: .dates(interval), title: title, dates: "",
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

    /// What was open when iOS closed the app, as Photos has it now. Nil when it is gone. A trip that got or lost
    /// photos meanwhile is known by its days.
    func find(_ was: Whereabouts) async -> Source? {
        if case .trip(let days) = was.kind { return trips.first { if case .trip(let now) = $0.kind { now.intersects(days) } else { false } } }
        if case .dates(let days) = was.kind, !knows(since: days.start) { return nil }
        let found = await current(Source(id: was.id, kind: was.kind, title: was.title, dates: "", photos: []))
        return found.photos.isEmpty ? nil : found
    }

    /// Three photos spread over the trip, starting well inside it: first frames are often of a departure hall.
    nonisolated static func covers(_ photos: [Photo]) -> [Photo] {
        let real = photos.filter { !$0.isScreenshot }
        guard real.count > 3 else { return real }
        return (0..<3).map { real[(real.count * (2 * $0 + 1)) / 6] }
    }

    // MARK: Decisions

    func change(_ body: (inout Decisions) -> Void) {
        let before = decisions
        body(&decisions)
        guard decisions != before else { return }
        isDirty = true
        if decisions.history.count >= before.history.count, decisions.history.last != before.history.last,
           let act = decisions.history.last?.act, [.yes, .no].contains(act) { gaveMark() }
        // The next try may be half a minute away, but it is true now.
        if isWaitingForFile { isUnsaved = true }
        save()
        nameNewPicks()
    }

    /// One writer at a time, always with the latest decisions. A failed try is repeated until it works.
    private func save() {
        guard saving == nil else { return }
        saving = Task {
            var tries = 0
            while isDirty || isWaitingForFile, !Task.isCancelled {
                do {
                    if isWaitingForFile {
                        let loaded = try file.load()
                        isWaitingForFile = false
                        take(loaded)
                    }
                    guard isDirty else { break }
                    let current = decisions
                    isDirty = false
                    do { try await file.save(current) } catch { isDirty = true; throw error }
                    isUnsaved = false
                    tries = 0
                } catch {
                    if isDirty { isUnsaved = true }
                    try? await Task.sleep(for: pauses[min(tries, pauses.count - 1)])
                    tries += 1
                }
            }
            if !Task.isCancelled { saving = nil }
        }
    }

    /// Waits until the last change is on disk, or the disk has refused it. Says which.
    func saved() async -> Bool {
        while saving != nil, !isUnsaved { try? await Task.sleep(for: .milliseconds(5)) }
        return !isUnsaved && !isDirty
    }

    /// The picks of one source, in post order.
    func picks(in ids: Set<String>) -> [String] { decisions.picks(in: ids) }

    /// How many photos of each trip are marked Yes.
    var tripPicks: [String: Int] {
        decisions.order.reduce(into: [:]) { counts, id in
            if decisions[id] == .yes, let trip = tripOf[id] { counts[trip, default: 0] += 1 }
        }
    }

    /// Whether a photo on a card is in the library. A shot is not done while a file is missing there that he
    /// marked Yes by itself, or after the other one was imported.
    func isImported(_ id: String) -> Bool {
        let importer = cards.importer
        guard importer.asset(of: id) != nil else { return false }
        guard CardPhoto.kind(of: id) == nil, decisions.isByFile(id) || importer.cameWhole(id) else { return true }
        return decisions.yes(of: id).allSatisfy { $0 == .video || importer.asset(of: CardPhoto.file($0, of: id)) != nil }
    }

    /// Takes back the last step made in one source and says which it was.
    func undo(in ids: Set<String>) -> Decisions.Undone? {
        var undone: Decisions.Undone?
        change { undone = $0.undo(in: ids) }
        return undone
    }

    /// Deleted photos keep their marks, for the day he recovers one. Undo steps are not saved.
    func forgetSteps(of deleted: Set<String>) {
        deletions += 1
        decisions.forgetSteps(of: deleted)
    }

    // MARK: The same photos on another phone

    @ObservationIgnored private var naming: Task<Void, Never>?

    /// Notes Photos' iCloud names for marked photos that have none yet, a moment after the last change.
    private func nameNewPicks() {
        naming?.cancel()
        naming = Task {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, access == .full || access == .limited else { return }
            // Shots on a card have no name in Photos. They are not lost, their card is only elsewhere.
            let open = decisions.marks.keys.filter { decisions.cloud[$0] == nil && !CardPhoto.isOnCard($0) }
            guard !open.isEmpty else { return }
            let names = await Task.detached(priority: .utility) { PhotoLibrary.cloudNames(of: open) }.value
            guard !names.isEmpty else { return }
            decisions.name(names)
            isDirty = true
            save()
        }
    }

    /// After a move to a new phone, photos have new names there. The iCloud names lead to them.
    private func matchCloudNames() async {
        let photos = photos, cloud = decisions.cloud
        guard !cloud.isEmpty else { return }
        let lost = await Task.detached(priority: .utility) { () -> [String: String] in
            let here = Set(photos.map(\.id))
            return cloud.filter { !here.contains($0.key) }
        }.value
        guard !lost.isEmpty else { return }
        let found = await Task.detached(priority: .utility) { PhotoLibrary.localNames(of: Array(lost.values)) }.value
        let names = lost.compactMapValues { found[$0] }.filter { $0.key != $0.value }
        guard !names.isEmpty else { return }
        decisions.rename(names)
        cards.importer.rename(names)
        isDirty = true
        save()
    }
}

/// Runs one at a time. Asked again meanwhile, however often, it runs once more. Everyone waits for the last.
@MainActor final class OneAtATime {
    private var running: Task<Void, Never>?
    private var isRunning = false, isAsked = false

    func run(_ work: @escaping @MainActor () async -> Void) async {
        isAsked = true
        if !isRunning {
            isRunning = true
            // It begins here and now: at the start of the app, the main thread is busy for long after.
            running = Task.immediate {
                while isAsked { isAsked = false; await work() }
                isRunning = false
            }
        }
        await running?.value
    }
}
