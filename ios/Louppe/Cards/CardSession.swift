import Foundation
import Observation

/// One card or camera, from the moment it is plugged in. It outlives a pulled cable: when the same
/// card returns, the session goes on with it, and so does the grid that is open.
@MainActor @Observable final class CardSession: Identifiable {
    enum State: Equatable {
        /// Found, and not opened yet.
        case waiting
        case listing
        case open
        case disconnected
        /// It cannot be read, and why.
        case closed(String)
    }

    let id = UUID().uuidString
    let name: String
    let isCamera: Bool
    let isFolder: Bool
    let maker: Int
    private(set) var state = State.waiting {
        // iOS stops talking to cameras half a minute after the screen went dark, and a full card may take minutes.
        didSet { Awake.keep(id, state == .listing) }
    }
    private(set) var shots: [String: CardPhoto] = [:]
    /// The drive that a folder lies on.
    var drive: Drive?
    /// The names of all shots.
    private(set) var ids: Set<String> = []
    /// In the order they were taken: every shot, or each of its files.
    private(set) var photos: [Photo] = []
    /// RAW and JPEG are photos of their own, side by side.
    var isSeparate = false {
        didSet { if isSeparate != oldValue, !shots.isEmpty { rows = []; arrange(Set(shots.keys)) } }
    }
    /// The same by shot. A list that grows a few times a second is not made anew each time.
    @ObservationIgnored private var rows: [Row] = []
    private struct Row { let id: String, date: Date, photos: [Photo], pairedWith: String? }
    /// What stands beside the RAW of a pair, such as JPEG. Nil while there is no pair.
    private(set) var pairedWith: String?
    /// Shots that Photos turns down, counted by type.
    private(set) var foreign: [String: Int] = [:]
    /// What the last list lacks, if it lacks something.
    private var gap: String?
    /// The list ended with an error.
    private var hasFailed = false
    /// The rest of the list never came, so a pair may show only one of its files.
    private var isTorn = false
    /// Its list came to the end since it was last opened, so no shot lacks a file. That stays true once the cable is pulled.
    private(set) var knowsAllFiles = false
    /// The card gives nothing out since it was listed, and why.
    private var lost: String?
    /// It has been listing for a while, and nothing came yet.
    private(set) var isSlow = false
    @ObservationIgnored private var slow: Task<Void, Never>?
    @ObservationIgnored var slowness = Duration.seconds(12)
    /// Goes up when the shots change.
    private(set) var revision = 0

    /// Called when shots were found, and when the card is gone.
    @ObservationIgnored var found: () -> Void = {}
    /// Told which files the shots have, before anything is shown of them.
    @ObservationIgnored var listed: ([CardPhoto]) -> Void = { _ in }
    /// A grid shows this card.
    @ObservationIgnored var isShown = false

    @ObservationIgnored private(set) var card: (any Card)?
    @ObservationIgnored private(set) var queue: CardQueue
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private let pictures: CardPictures

    init(_ card: any Card, pictures: CardPictures = .shared) {
        (self.card, name, isCamera, isFolder, maker, self.pictures) = (card, card.name, card.isCamera, card.isFolder, card.maker, pictures)
        queue = CardQueue(width: card.isCamera ? 1 : 3)
    }

    var isConnected: Bool { state != .disconnected }
    var isClosed: Bool { if case .closed = state { true } else { false } }
    /// Said beside a list that is there but may lack something.
    var problem: String? { lost ?? gap }
    /// Something broke off, and `open` tries once more.
    var isCutShort: Bool { hasFailed || lost != nil }
    /// Every pair has both its files. Before that nothing is imported.
    var isComplete: Bool { state == .open && !isTorn && lost == nil }
    var source: Source { Source(id: "card-" + id, kind: .card(id), title: name, dates: "", photos: photos, isSeparate: isSeparate) }

    /// Takes in what was found, changed or removed of the shots.
    private func arrange(_ changed: Set<String>) {
        if !ids.isDisjoint(with: changed) { rows.removeAll { changed.contains($0.id) } }
        for id in changed {
            guard let shot = shots[id] else { ids.remove(id); continue }
            ids.insert(id)
            rows.append(Row(id: id, date: shot.photo.date, photos: (isSeparate ? shot.separate : [shot]).map(\.listed), pairedWith: shot.isPair ? shot.listed.files?.still : nil))
        }
        rows.sort { $0.date == $1.date ? $0.id < $1.id : $0.date < $1.date }
        photos = rows.flatMap(\.photos)
        let stills = Set(rows.lazy.compactMap(\.pairedWith))
        pairedWith = stills.count == 1 ? stills.first : stills.isEmpty ? nil : "JPEG"
        revision += 1
    }

    // MARK: Listing

    /// Asks once more after a failure too.
    func open() {
        guard let card, state != .listing, state != .open || isCutShort, state != .disconnected else { return }
        state = .listing
        (gap, lost, hasFailed, isTorn, knowsAllFiles) = (nil, nil, false, false, false)
        card.onLost { [weak self, weak card] why in
            Task { @MainActor in
                guard let self, let card, self.card === card else { return }
                self.lost = why
                // It was locked, and no longer is.
                if why == nil, case .closed = self.state { self.open() }
            }
        }
        work = Task { [queue] in await queue.whileListing { await self.list(card) } }
        isSlow = false
        slow?.cancel()
        slow = Task { [weak self, slowness] in
            try? await Task.sleep(for: slowness)
            guard !Task.isCancelled, let self, state == .listing, shots.isEmpty else { return }
            isSlow = true
        }
    }

    private func list(_ card: any Card) async {
        var assembler = CardAssembler(), heads = 0
        // Shots left from before the cable was pulled, until the card shows them again.
        var missing = Set(shots.keys)
        let (events, event) = AsyncStream.makeStream(of: Event.self)
        let listing = Task {
            do {
                for try await files in card.list() { event.yield(.files(files)) }
                event.yield(.end(nil))
            } catch { event.yield(.end(error)) }
        }
        var reading: [Task<Void, Never>] = []
        // For the log: whether the photos he most likely looks for came first.
        let start = ContinuousClock.now
        var newest: (file: CardFile, time: Duration?)?
        defer { listing.cancel(); for task in reading { task.cancel() }; event.finish() }

        var fresh: [CardPhoto] = [], shown = ContinuousClock.now, isListed = false, failure: (any Error)?, unread = 0, isTicking = false
        let queue = queue
        func show(isEnd: Bool = false) {
            // A shot is back and lacks a file that it had. Its partner is probably still to come, and until
            // then the tile of that file, and the viewer that may be open on it, stay. Only a list that came
            // to its end without an error says that the file is gone.
            var held: [CardPhoto] = []
            for (index, shot) in fresh.enumerated() where missing.contains(shot.id) {
                guard let old = shots[shot.id], !old.kinds.isSubset(of: shot.kinds) else { continue }
                if !isEnd { held.append(shot) } else if failure != nil { (fresh[index].raw, fresh[index].still) = (shot.raw ?? old.raw, shot.still ?? old.still) }
            }
            defer { fresh = held }
            if !held.isEmpty { let ids = Set(held.map(\.id)); fresh.removeAll { ids.contains($0.id) } }
            guard !fresh.isEmpty else { return }
            pictures.add(fresh, on: card, queue: queue)
            for shot in fresh {
                shots[shot.id] = shot
                // Tiles that were never read before the cable was pulled are asked for again.
                if missing.remove(shot.id) != nil { for id in [shot.id] + shot.separate.map(\.id) { PhotoEdits.shared.changed(id) } }
            }
            listed(fresh)
            arrange(Set(fresh.map(\.id)))
            shown = .now
            found()
        }
        func name(_ new: CardAssembler.New, _ head: PictureFile.Head?) {
            let (named, awaited) = assembler.finish(new, head)
            for one in named {
                if let thumbnail = one.head?.thumbnail {
                    ImageLoader.shared.roughTile(thumbnail, of: one.shot.id)
                    // The files of a pair show the same picture.
                    for kind in one.shot.kinds { ImageLoader.shared.roughTile(thumbnail, of: CardPhoto.file(kind, of: one.shot.id)) }
                }
                fresh.append(one.shot)
            }
            for file in awaited { Task { await queue.hurry(Self.key(file)) } }
        }
        for await next in events {
            guard !Task.isCancelled else { return }
            switch next {
            case .files(let files):
                var started: [CardAssembler.New] = []
                for file in files {
                    switch assembler.place(file) {
                    case .twice: break
                    case .partner(let id):
                        // Without a name yet, the shot takes its partner along when it gets one.
                        guard let id, let both = assembler.files(of: file), var shot = fresh.first(where: { $0.id == id }) ?? shots[id] else { break }
                        (shot.raw, shot.still) = both
                        fresh.removeAll { $0.id == id }
                        fresh.append(shot)
                    case .new(let new): started.append(new)
                    }
                }
                heads += started.count
                // The queue puts them in this order too, but it takes the first one at once.
                for new in started.sorted(by: { $0.file.age > $1.file.age }) {
                    if newest.map({ new.file.age > $0.file.age }) ?? true { newest = (new.file, nil) }
                    reading.append(Task {
                        do {
                            let head = try await Self.head(new.file, card, queue)
                            event.yield(.head(new, .success(head)))
                        } catch { event.yield(.head(new, .failure(error))) }
                    })
                }
            case .head(let new, let result):
                heads -= 1
                switch result {
                case .success(let head):
                    if new.file == newest?.file { newest?.time = start.duration(to: .now) }
                    name(new, head)
                case .failure(CardError.disconnected): failure = failure ?? CardError.disconnected
                case .failure(is CancellationError): return
                // The card closed, which says nothing about this file.
                case .failure(CardError.closed(let why)): failure = failure ?? CardError.closed(why)
                case .failure:
                    // It still gets a tile, which says that it cannot be read.
                    unread += 1
                    name(new, nil)
                }
            case .tick: isTicking = false
            case .end(let error):
                isListed = true
                failure = failure ?? error
            }
            let isDone = isListed && heads == 0
            // The first ones at once, then a few times a second.
            if photos.isEmpty && fresh.count >= 12 || shown.duration(to: .now) > .milliseconds(400) || isDone { show(isEnd: isDone) }
            // The rest must not wait for a card that has gone quiet.
            if !fresh.isEmpty, !isTicking {
                isTicking = true
                Task { try? await Task.sleep(for: .milliseconds(450)); event.yield(.tick) }
            }
            if (failure as? CardError) == .disconnected { show(); return disconnect() }
            if isDone { break }
        }
        guard !Task.isCancelled else { return }
        if let time = newest?.time { CardLog.shared.write("the newest shot was read \(CardLog.seconds(time)) after opening, all after \(CardLog.seconds(start.duration(to: .now)))") }
        foreign = card.foreign
        if let failure, shots.isEmpty { state = .closed(failure.localizedDescription); return }
        // Deleted on the camera since, or on another card.
        if !missing.isEmpty, failure == nil {
            for id in missing { shots[id] = nil }
            pictures.remove(missing, of: card)
            arrange(missing)
        }
        gap = failure.map(\.localizedDescription) ?? (unread == 0 ? nil : unread == 1 ? "1 file can’t be read." : "\(unread) files can’t be read.")
        hasFailed = failure != nil
        isTorn = if case .partly? = failure as? CardError { false } else { hasFailed }
        knowsAllFiles = !isTorn
        state = .open
    }

    private static func key(_ file: CardFile) -> String { "head " + file.path }

    /// The name of a shot depends on this, so one lost answer must not decide it.
    private static func head(_ file: CardFile, _ card: any Card, _ queue: CardQueue) async throws -> PictureFile.Head {
        var tries = 0
        while true {
            let pauses = Foreground.shared.pauses
            do { return try await queue.run(key(file), .listing, file.age) { try await PictureFile(file: file, card: card).head() } } catch {
                if error is CancellationError || (error as? CardError) == .disconnected { throw error }
                if case .closed? = error as? CardError { throw error }
                // In the background nothing is answered, which says nothing about the file.
                if Foreground.shared.pauses == pauses { tries += 1 }
                if tries == 3 { throw error }
                await Foreground.shared.wait()
                try await Task.sleep(for: .milliseconds(300 * tries))
            }
        }
    }

    private enum Event: Sendable {
        case files([CardFile]), head(CardAssembler.New, Result<PictureFile.Head, any Error>), tick, end((any Error)?)
    }

    // MARK: Coming and going

    /// The shots stay, with what has been read of them.
    func disconnect() {
        guard state != .disconnected else { return }
        work?.cancel()
        work = nil
        if let card {
            card.close()
            pictures.remove(shots.keys, of: card)
        }
        card = nil
        state = .disconnected
        found()
    }

    /// The same card is back.
    func reconnect(_ card: any Card) {
        self.card = card
        queue = CardQueue(width: card.isCamera ? 1 : 3)
        state = .waiting
        open()
    }

    /// What a folder chosen in place of this card, which is gone, turned out to be.
    enum Successor {
        /// Not known yet, as none of its shots is.
        case unknown
        /// It holds the same shots, and this session goes on with it.
        case same
        case other
        /// It is gone too.
        case gone
    }

    func successor(_ new: CardSession) -> Successor {
        if isConnected { return .same }
        if !new.isConnected { return .gone }
        // The first shots tell at once whether this session takes it over: see `CardCenter.match`.
        return new.photos.isEmpty && (new.state == .waiting || new.state == .listing) ? .unknown : .other
    }

    /// Whether this other card holds shots of this one.
    func isSameCard(as other: CardSession) -> Bool { other.shots.keys.contains { shots[$0] != nil } }

    /// Gives the connection to another session.
    func handOver() -> (any Card)? {
        work?.cancel()
        work = nil
        defer { card = nil; state = .disconnected }
        return card
    }
}
