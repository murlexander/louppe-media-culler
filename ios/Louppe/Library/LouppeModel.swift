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
    /// The photos and trips are those of Photos, the newest of them at least. Home stands before that.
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
    /// What Home showed last time, until Photos has said what there is now. Meanwhile `homeTrips`, `recentAlbums`,
    /// `mediaTypes` and `albumPicks` are from it. Everything else here is only ever what Photos says.
    private(set) var remembered: HomeMemory?
    /// The trips that Home shows, as their cards show them.
    private(set) var homeTrips: [HomeMemory.Trip] = []
    @ObservationIgnored private var hasRecalled = false
    /// What is on disk for the next start.
    @ObservationIgnored private var written: HomeMemory?
    @ObservationIgnored private var writesSoon: Task<Void, Never>?
    /// How often photos had been deleted here when the lists were last set.
    @ObservationIgnored private var trueAt = -1
    /// The first albums and the media types on Home are those of Photos, before all albums have been counted.
    @ObservationIgnored private var hasFirstAlbums = false
    @ObservationIgnored private var hasTypes = false
    /// Goes up with every change of a mark, and where it stood when the picks of an album were counted.
    @ObservationIgnored private var marks = 0
    @ObservationIgnored private var counted: [String: Int] = [:]
    /// Waits for the marks to look once more.
    @ObservationIgnored private var awaitsMarks: Task<Void, Never>?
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
    private(set) var opening: Task<Void, Never>?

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
        let before = access
        access = switch PHPhotoLibrary.authorizationStatus(for: .readWrite) {
        case .authorized: .full
        case .limited: .limited
        case .notDetermined: .unknown
        default: .denied
        }
        if access == .full { recall() } else { forgetHome(after: before) }
    }

    // MARK: Last time's Home

    /// Read once, before Home is drawn for the first time, and only with access to all photos.
    private func recall() {
        guard !hasRecalled else { return }
        hasRecalled = true
        guard !isLoaded, shelves == nil, let memory = HomeMemory.read() else { return CoverPack.shared.open() }
        // The pictures of last time, and one question to Photos whether their photos are still there.
        CoverPack.shared.open(asking: Set(memory.trips.flatMap(\.covers) + memory.albums.compactMap(\.cover)))
        (remembered, written) = (memory, memory)
        homeTrips = memory.trips
        recentAlbums = memory.albums.map(\.album)
        mediaTypes = memory.types.map(\.album)
        albumPicks = memory.picks
        LaunchLog.mark(.remembered)
    }

    /// Without access to all photos nothing is kept, and nothing that was read with it stays on the screen.
    private func forgetHome(after before: Access) {
        forgetFile()
        CoverPack.shared.forget()
        // Also when access was taken away while the app was closed.
        if access != before { memory.forget() }
        guard remembered != nil || before == .full else { return }
        remembered = nil
        (photos, trips, tripOf, bursts, homeTrips) = ([], [], [:], [:], [])
        (shelves, recentAlbums, mediaTypes, albums, albumPicks) = (nil, [], [], [], [:])
        (isLoaded, isWhole, hasFirstAlbums, hasTypes) = (false, false, false, false)
        // A look that is underway was begun with the other access.
        deletions += 1
    }

    private func forgetFile() {
        HomeMemory.forget()
        (written, counted) = (nil, [:])
    }

    /// The answer to the one question about the pictures of last time, before anything else is read. A photo that
    /// was deleted or hidden since leaves Home at once, and the pack with it.
    private func check() async {
        let gone = await CoverPack.shared.check()
        guard !gone.isEmpty, remembered != nil else { return }
        let trips = homeTrips.map { var trip = $0; trip.covers.removeAll(where: gone.contains); return trip }
        if !isLoaded, trips != homeTrips { homeTrips = trips }
        let albums = recentAlbums.map { album in
            guard let cover = album.cover, gone.contains(cover) else { return album }
            return PhotoLibrary.Album(id: album.id, title: album.title, count: album.count, cover: nil, canAdd: album.canAdd, end: album.end, symbol: album.symbol)
        }
        if shelves == nil, albums != recentAlbums { recentAlbums = albums }
    }

    /// Home's trips are those of Photos from here on.
    private func show(_ trips: [Source]) {
        let shown = trips.prefix(HomeCount.mostTrips).map(HomeMemory.Trip.init)
        if homeTrips != shown { homeTrips = shown }
    }

    /// The trip that Photos has now for one on Home. Nil while that is not known, and when it is gone.
    func trip(_ shown: HomeMemory.Trip) -> Source? { isLoaded ? shown.now(among: trips, isWhole: isWhole) : nil }

    /// How many photos of each trip on Home are marked Yes: last time's numbers until photos and marks are read.
    var homePicks: [String: Int] {
        if let remembered, !isLoaded || isWaitingForFile { return remembered.picks }
        return tripPicks
    }

    /// Everything on Home is what Photos says: at the end of a look, and before that as soon as the trips, the
    /// first albums and the media types are. The hundreds of albums that Home does not show are not waited for.
    private var isHomeTrue: Bool {
        isLoaded && (isWhole && shelves != nil && remembered == nil || shelves == nil && hasFirstAlbums && hasTypes)
    }

    /// The photos whose pictures Home shows, as Photos has them now. Nil while any of it is from last time.
    var homeCovers: (trips: [String], albums: [String])? {
        guard access == .full, isHomeTrue else { return nil }
        return (homeTrips.flatMap(\.covers), recentAlbums.prefix(Self.firstAlbums).compactMap(\.cover))
    }

    /// Keeps what Home shows for the next start, once all of it is true, the marks are read and nothing was
    /// deleted here since. Asked when the trips, the first albums and the media types are there, after each look
    /// at the library and when the app leaves the front, so that a short first visit leaves a Home behind too.
    func remember() {
        guard access == .full, isHomeTrue, !isWaitingForFile, trueAt == deletions,
              PHPhotoLibrary.shared().unavailabilityReason == nil else { return }
        // Nothing to draw from, and an older picture must not outlive it. Whether there is nothing is known at the end.
        guard !photos.isEmpty else { return isWhole ? forgetFile() : () }
        let albums = Array(recentAlbums.prefix(Self.firstAlbums)), trips = tripPicks
        var picks: [String: Int] = [:]
        for trip in homeTrips { picks[trip.id] = trips[trip.id] }
        // A number counted before the last mark may be old, and is left out. Until one is counted in a run
        // without a new mark, the number of last time stands.
        for album in albums {
            if counted[album.id] == marks { picks[album.id] = albumPicks[album.id].flatMap { $0 > 0 ? $0 : nil } }
            else if marks == 0, counted[album.id] == nil { picks[album.id] = written?.picks[album.id] }
        }
        let now = Date.now, memory = HomeMemory(trips: homeTrips, albums: albums.map(HomeMemory.Album.init), types: mediaTypes.map(HomeMemory.Album.init),
                                                newest: photos.last { !$0.isScreenshot && $0.date <= now }?.date, picks: picks,
                                                // Until all are counted, what was true last time stands.
                                                hasMoreTrips: isWhole || self.trips.count > homeTrips.count ? self.trips.count > homeTrips.count : written?.hasMoreTrips,
                                                hasMoreAlbums: shelves != nil ? recentAlbums.count > albums.count : written?.hasMoreAlbums)
        guard memory != written else { return }
        written = memory
        let order = HomeMemory.order()
        Task.detached(priority: .utility) { memory.write(order) }
    }

    /// The pictures of what Home shows, for the next start.
    private func keepCovers() {
        if let covers = homeCovers { CoverPack.shared.keep(covers.trips.map { Cover(id: $0, shape: .trip) } + covers.albums.map { Cover(id: $0, shape: .album) }) }
    }

    /// A moment after the picks of the albums on Home have been counted, for all of them at once.
    private func rememberSoon() {
        guard writesSoon == nil else { return }
        writesSoon = Task {
            try? await Task.sleep(for: .seconds(1))
            writesSoon = nil
            remember()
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
        #if DEBUG
        // For a look at Home as it stands before the library is read.
        if !isLoaded, let wait = ProcessInfo.processInfo.environment["POCKET_WAIT"].flatMap(Double.init) { try? await Task.sleep(for: .seconds(wait)) }
        #endif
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
        await check()
        let before = deletions, memory = memory, isFirst = self.shelves == nil
        // Hundreds of albums take longer than the trips, so Home opens with the few it shows.
        let first = Task.detached(priority: .userInitiated) { isFirst ? PhotoLibrary.firstAlbums(Self.firstAlbums, memory) : [] }
        let types = Task.detached(priority: .userInitiated) { () -> [PhotoLibrary.Album] in _ = await first.value; return isFirst ? PhotoLibrary.types() : [] }
        if isFirst {
            (hasFirstAlbums, hasTypes) = (false, false)
            Task {
                let first = await first.value
                await ImageLoader.shared.prepare(first.compactMap(\.cover))
                if self.shelves == nil, !first.isEmpty, recentAlbums != first { recentAlbums = first }
                if self.shelves == nil, !first.isEmpty { LaunchLog.mark(.albums) }
                let types = await types.value
                guard self.shelves == nil else { return }
                if !types.isEmpty, mediaTypes != types { mediaTypes = types }
                if !types.isEmpty { LaunchLog.mark(.types) }
                // Home may be all true now, long before the last album is counted.
                (hasFirstAlbums, hasTypes) = (recentAlbums == first, mediaTypes == types)
                remember()
                keepCovers()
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
        // Before the albums, which may be hundreds: a card says meanwhile what is left to import.
        await compare()
        // Hundreds of albums that have not been counted yet come last. Home shows those it has room for.
        await ImageLoader.shared.prepare(covers)
        await take(Task.detached(priority: .utility) { PhotoLibrary.shelves(memory) }.value)
        // From here on nothing on Home is from last time.
        if remembered != nil { remembered = nil }
        remember()
        keepCovers()
        LaunchLog.counts(photos: photos.count, albums: albums.count)
        readAhead()
        // What was read stays for the next start. If something kept from before proves wrong, it is gone, and this looks again.
        Task(priority: .utility) { if await !memory.save() { await load() } }
    }

    /// Compares the marks and the imports with the library, which needs both read: without the marks an imported
    /// photo would lose its Yes, and photos would be looked for under names they no longer have. While the marks
    /// are missing, it looks once more when they are there.
    private func compare() async {
        guard isWaitingForFile else {
            await matchCloudNames()
            return await cards.importer.refresh()
        }
        guard awaitsMarks == nil else { return }
        awaitsMarks = Task {
            while isWaitingForFile { try? await Task.sleep(for: .seconds(1)) }
            awaitsMarks = nil
            await load()
        }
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
        show(trips)
        (isLoaded, isWhole, trueAt) = (true, true, before)
        LaunchLog.mark(.trips)
        LaunchLog.mark(.whole)
        // The albums on Home may have been true for a while.
        remember()
        keepCovers()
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
        show(trips)
        (isLoaded, trueAt) = (true, before)
        LaunchLog.mark(.trips)
        remember()
        keepCovers()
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
        LaunchLog.mark(.albums)
        LaunchLog.mark(.types)
    }

    /// Counts the photos marked Yes in an album that is on screen.
    func countPicks(in album: PhotoLibrary.Album) async {
        // An older pick may belong to a burst that has not been read yet. The next `revision` asks again.
        // Nor before the marks are read: none of them is not the same as none marked.
        guard isWhole, !isWaitingForFile else { return }
        let picks = decisions.order.filter { !CardPhoto.isOnCard($0) }, bursts = bursts, stamp = marks
        let count = picks.isEmpty ? 0 : await Task.detached(priority: .userInitiated) { PhotoLibrary.count(of: picks, bursts: bursts, inAlbum: album.id) }.value
        guard !Task.isCancelled else { return }
        counted[album.id] = stamp
        rememberSoon()
        guard albumPicks[album.id] != count else { return }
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

    // MARK: Decisions

    func change(_ body: (inout Decisions) -> Void) {
        let before = decisions
        body(&decisions)
        guard decisions != before else { return }
        isDirty = true
        marks += 1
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

    /// The picks of one source.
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

    /// Clears marks in one step. What was imported from a card got its Yes from there, so it loses it too.
    func clear(_ marked: [String]) {
        let copies = cards.importer.copies(of: marked.filter { decisions[$0] == .yes })
        change { $0.clear(marked, copies: copies) }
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
        // What is kept for the next start may show one of them. The next look at the library keeps it anew.
        forgetFile()
        CoverPack.shared.drop(deleted)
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
