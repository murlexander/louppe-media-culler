import Foundation
import Observation
import Photos
import UIKit

/// Brings shots from a card into the Photos library, one after another in the order given. A shot
/// counts as arrived only when it was seen in the library. While Photos takes one in, the next is
/// already copied from the card, so that neither waits for the other.
@MainActor @Observable final class Importer {
    struct Progress: Equatable {
        var card: String
        var total: Int
        /// Seen in the library.
        var arrived = 0
        var bytes: Int64 = 0
        var totalBytes: Int64
        /// Waiting for the app to come back to the front.
        var isPaused = false
        /// He tapped Stop, and what is on its way still arrives.
        var isStopping = false
    }

    struct Failure: Equatable, Identifiable { var id: String; var name: String; var reason: String }

    /// One photo to be: a shot, and those of its files that go into it.
    struct Job: Equatable, Sendable {
        var shot: CardPhoto
        var files: [CardFile]
        /// Its name in the journal. A shot whose files were imported one after the other has two.
        var key: String
        /// He was asked, because some of this shot was imported before.
        var isAsked = false
        /// The card shows both files of the shot, and none that is marked Yes stays behind.
        var isWhole = false

        var size: Int64 { files.reduce(0) { $0 + $1.size } }

        /// The name of the second photo, made of the file that was left out at first.
        static func key(_ shot: String, _ kind: CardFile.Kind) -> String { CardPhoto.file(kind, of: shot) }
        static func shot(_ key: String) -> String { CardPhoto.shot(of: key) }
    }

    enum End: Equatable {
        case done
        case stopped
        case disconnected
        case full
        /// Nothing more can be imported now, and why.
        case refused(String)
    }

    struct Outcome: Equatable {
        var end: End
        var card: String
        var total: Int
        var arrived: Int
        var failures: [Failure]
        /// How many of those that arrived have a place that was guessed.
        var guessed = 0
        var left: Int { total - arrived }
    }

    private(set) var progress: Progress?
    private(set) var outcome: Outcome?
    /// The end of an import that he has not been told of yet.
    private(set) var untold: Outcome?
    /// Shots seen in the library, by their names on the card. The second photo of a shot stands here under
    /// its own name, and under that of the shot too when the first one is gone.
    private(set) var imported: [String: String] = [:]
    /// The same without the latter: what each entry of the journal stands for.
    private var seen: [String: String] = [:]
    /// Shots that did arrive, and whose photos the app no longer sees. They may be deleted or hidden, or
    /// he allows the app only some of his photos.
    private(set) var missing: Set<String> = []
    /// An import that the end of the app cut short, until it has been read.
    private(set) var interrupted: Outcome?

    var isRunning: Bool { progress != nil }

    /// Told of every shot that arrived. Answers whether its mark is safely on disk.
    @ObservationIgnored var arrived: (_ shot: String, _ asset: String) async -> Bool = { _, _ in true }
    /// Everything he asked for has arrived.
    @ObservationIgnored var finishedWhole: () -> Void = {}
    /// Returns when the app is at the front.
    @ObservationIgnored var untilActive: () async -> Void = { await Foreground.shared.wait() }
    @ObservationIgnored var freeSpace: () -> Int64 = { Importer.freeSpace }

    @ObservationIgnored private let journal: ImportJournal
    @ObservationIgnored private let store: any PhotoStore
    @ObservationIgnored private let folder: URL
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var ahead: Ahead?
    /// Tells the imports apart: what is left of one that ended says nothing about the next.
    @ObservationIgnored private var number = 0
    /// The card of the import underway, and that of the last one.
    private var session: String?
    private var endedSession: String?
    /// The guessed places of the import underway, by shot, and all that were guessed for one since the app started.
    @ObservationIgnored private var places: [String: PlaceGuess.Place] = [:]
    @ObservationIgnored private var guessed: [String: PlaceGuess.Place] = [:]
    @ObservationIgnored private var isJournalRead = false
    /// The journal was held against the library.
    @ObservationIgnored private var isChecked = false

    init(journal: ImportJournal = .standard, store: any PhotoStore = PhotosStore(), folder: URL = URL.temporaryDirectory.appending(path: "import")) {
        (self.journal, self.store, self.folder) = (journal, store, folder)
        // Whatever an earlier import left behind half read.
        try? FileManager.default.removeItem(at: folder)
    }

    func isBusy(with session: CardSession) -> Bool { isRunning && self.session == session.id }

    /// What the sheet of one card shows. An import from another card is not its business.
    func progress(of session: CardSession) -> Progress? { isBusy(with: session) ? progress : nil }
    func outcome(of session: CardSession) -> Outcome? { endedSession == session.id ? outcome : nil }
    func untold(of session: CardSession) -> Outcome? { endedSession == session.id ? untold : nil }
    func told(_ session: CardSession) { if untold(of: session) != nil { untold = nil } }

    nonisolated static var freeSpace: Int64 {
        (try? URL.homeDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage) ?? 0
    }

    /// Kept free for the phone itself.
    nonisolated static let reserve: Int64 = 200 << 20

    // MARK: What to import

    private nonisolated static func files(of entry: ImportJournal.Entry?) -> Set<CardFile.Kind> {
        entry.map { $0.files.isEmpty ? [.raw, .still, .video] : $0.files } ?? []
    }

    /// What was imported so far, taken out once to be asked about many shots. The bar asks about every pick at each mark.
    struct Past {
        fileprivate let seen: [String: String], imported: [String: String], missing: Set<String>
        fileprivate let entries: [String: ImportJournal.Entry], replacements: [String: ImportJournal.Entry]

        func callAsFunction(_ id: String) -> PastShot {
            var past = PastShot()
            // Most were never imported.
            guard imported[id] != nil || !missing.isEmpty else { return past }
            var known: [ImportJournal.Entry] = []
            for key in [id, Job.key(id, .raw), Job.key(id, .still)] {
                let isMissing = missing.contains(key)
                if isMissing { past.lost.formUnion(Importer.files(of: entries[key])) }
                if let asset = seen[key] {
                    let entry = [replacements[key], entries[key]].lazy.compactMap(\.self).first { $0.asset == asset }
                    past.found.append((asset, Importer.files(of: entry)))
                    if let entry { known.append(entry) }
                } else if isMissing, let entry = entries[key] { known.append(entry) }
            }
            past.isWhole = !known.isEmpty && known.allSatisfy(\.isWhole)
            return past
        }
    }

    /// What was imported of one shot.
    struct PastShot {
        /// The photos in the library that hold files of it, and which.
        fileprivate var found: [(asset: String, files: Set<CardFile.Kind>)] = []
        /// The kinds of its files that were imported and can no longer be found.
        fileprivate(set) var lost: Set<CardFile.Kind> = []
        /// Whether everything that was marked Yes of it when it was imported came along. A file that is marked
        /// Yes and not imported got its mark after that, so the mark is all it takes to bring it.
        fileprivate(set) var isWhole = false

        /// The kinds of its files that are in the library.
        var there: Set<CardFile.Kind> { found.reduce(into: []) { $0.formUnion($1.files) } }

        /// Whether nothing of it was imported so far.
        var isNew: Bool { there.isEmpty && lost.isEmpty }

        /// Whether one of these files was imported and can no longer be found.
        func isMissing(_ files: [CardFile]) -> Bool { let there = there; return files.contains { lost.contains($0.kind) && !there.contains($0.kind) } }

        func asset(_ kind: CardFile.Kind) -> String? { found.first { $0.files.contains(kind) }?.asset }

        /// The photos in the library that hold these files. There are two if the files came one after the other.
        func assets(_ files: [CardFile]) -> [String] {
            files.reduce(into: []) { found, file in if let asset = asset(file.kind), !found.contains(asset) { found.append(asset) } }
        }
    }

    var past: Past { Past(seen: seen, imported: imported, missing: missing, entries: journal.entries, replacements: journal.replacements) }

    /// The kinds of its files that are in the library.
    func there(_ shot: CardPhoto) -> Set<CardFile.Kind> { past(shot.id).there }

    /// The photo in the library that a shot became, or the one that holds a file of it.
    func asset(of id: String) -> String? {
        guard let kind = CardPhoto.kind(of: id) else { return imported[id] }
        return past(CardPhoto.shot(of: id)).asset(kind)
    }

    /// The photos in the library that hold files of this shot.
    func assets(of shot: CardPhoto) -> [String] { past(shot.id).assets(shot.files) }

    /// The photos in the library that came of these on a card, by the names of shots or of their files.
    func copies(of ids: [String]) -> [String] {
        let past = past
        return ids.filter(CardPhoto.isOnCard).flatMap { id in
            let shot = past(CardPhoto.shot(of: id))
            return (CardPhoto.kind(of: id).map { [$0] } ?? [.raw, .still, .video]).compactMap(shot.asset)
        }
    }

    /// What is left to import of a shot, or nil. Two things happen only when he asks for them: `again`
    /// imports what the app no longer finds in the library, and `rest` a file that was left out before.
    /// Photos cannot add a file to a photo it has, so the rest becomes a photo of its own.
    func job(_ shot: CardPhoto, again: Bool = false, rest: Bool = false) -> Job? {
        let wanted = shot.files, past = past(shot.id), there = past.there, lost = past.lost
        guard !wanted.isEmpty else { return nil }
        if there.isEmpty, lost.isEmpty { return Job(shot: shot, files: wanted, key: shot.id, isWhole: true) }
        let files = wanted.filter { !there.contains($0.kind) && (lost.contains($0.kind) ? again : rest) }
        guard let first = files.first else { return nil }
        // An entry that tells of other files too must stay, or they would count as never imported.
        let kinds = Set(files.map(\.kind)), isWhole = kinds.union(there).isSuperset(of: wanted.map(\.kind)), entries = journal.entries
        let isFree = Self.files(of: entries[shot.id]).isSubset(of: kinds)
        return Job(shot: shot, files: files, key: isFree ? shot.id : Job.key(shot.id, first.kind), isAsked: true, isWhole: isWhole)
    }

    /// Whether everything that was marked Yes of this shot when it was imported came along.
    func cameWhole(_ shot: String) -> Bool { past(shot).isWhole }

    /// Whether a file of this shot was imported and can no longer be found.
    func isMissing(_ shot: CardPhoto) -> Bool { past(shot.id).isMissing(shot.files) }

    /// Whether one file of a pair is imported and the other, which he wants now, never was.
    func hasRest(_ shot: CardPhoto) -> Bool {
        let past = past(shot.id), known = past.there.union(past.lost)
        return !known.isEmpty && shot.files.contains { !known.contains($0.kind) }
    }

    /// What a search for places has to know of earlier imports.
    struct EarlierPlaces: Sendable {
        fileprivate let entries: [String: ImportJournal.Entry], replacements: [String: ImportJournal.Entry], guessed: [String: PlaceGuess.Place]

        /// What was guessed for shots before. It stays the same for their other file and when an import goes on.
        var given: [String: PlaceGuess.Place] {
            var given: [String: PlaceGuess.Place] = [:]
            // Where a shot became two photos, the first of them decides.
            for entries in [entries, replacements] { for key in entries.keys.sorted().reversed() { if let guess = entries[key]?.guess { given[Job.shot(key)] = guess } } }
            return given.merging(guessed) { $1 }
        }

        /// Photos that Louppe brought into the library and whose place may be a guess, or their moment wrong.
        var doubtful: Set<String> { Set([entries, replacements].flatMap { $0.values.filter { !$0.isProof }.map(\.asset) }) }
    }

    /// Nil while the journal can’t be read. Then nobody knows which photos were guessed.
    var earlierPlaces: EarlierPlaces? {
        guard (try? readJournal()) != nil else { return nil }
        return EarlierPlaces(entries: journal.entries, replacements: journal.replacements, guessed: guessed)
    }

    // MARK: What is there already

    /// Reads the journal and holds it against the library, which may have changed since.
    func refresh() async {
        do { try readJournal() } catch { return }
        // An import that started meanwhile knows better.
        guard await compare(unless: { self.isRunning }) else { return }
        if outcome == nil, let run = journal.run, !run.hasEnded {
            let replacements = journal.replacements
            let arrived = run.shots.count { key in
                // The entry a new import was to replace says nothing about that import.
                if let new = replacements[key] { return seen[key] == new.asset }
                return seen[key] != nil || missing.contains(key)
            }
            // Closed after the last photo: nothing was cut short.
            if arrived == run.total { try? journal.end() } else { interrupted = Outcome(end: .stopped, card: run.card, total: run.total, arrived: arrived, failures: []) }
        }
    }

    private func readJournal() throws {
        if !isJournalRead { try journal.load(); isJournalRead = true }
    }

    /// Answers whether it came to an end.
    private func compare(unless isOver: () -> Bool = { false }) async -> Bool {
        let open = journal.entries.filter { !$0.value.isDone }.merging(journal.replacements) { $1 }
        let present = await store.present((Array(journal.entries.values) + Array(open.values)).map(\.asset))
        if isOver() { return false }
        for (key, entry) in open where present.contains(entry.asset) { await settle(key, entry.asset) }
        if isOver() { return false }
        let entries = journal.entries
        // A replacement whose mark could not be saved is still open, and is there.
        seen = entries.merging(journal.replacements.filter { present.contains($0.value.asset) }) { $1 }.compactMapValues { present.contains($0.asset) ? $0.asset : nil }
        // The journal says that these arrived, and not finding them does not make it wrong.
        missing = Set(entries.filter { $0.value.isDone && seen[$0.key] == nil }.keys)
        imported = seen
        for (key, asset) in seen where seen[Job.shot(key)] == nil { imported[Job.shot(key)] = asset }
        isChecked = true
        return true
    }

    /// The photo is in the library: its mark goes with it, and only then is the shot done.
    private func settle(_ key: String, _ asset: String) async {
        // Without this line, the next start finds the photo by its name and gets here again.
        if await arrived(Job.shot(key), asset) { try? journal.done(key) }
        (seen[key], imported[key]) = (asset, asset)
        let shot = Job.shot(key)
        if seen[shot] == nil { imported[shot] = asset }
        missing.remove(key)
    }

    /// On a new phone this comes before anything else has read the journal.
    func rename(_ names: [String: String]) {
        do { try readJournal(); try journal.rename(names) } catch { CardLog.shared.write("renaming earlier imports: \(CardLog.describe(error))") }
    }

    func readInterruption() {
        interrupted = nil
        try? journal.end()
    }

    /// The outcome was read.
    func close(_ session: CardSession) { if endedSession == session.id { (outcome, untold) = (nil, nil) } }

    // MARK: Importing

    func start(_ shots: [CardPhoto], from session: CardSession) { start(shots.compactMap { job($0) }, from: session) }

    /// `search` has the places for shots without one of their own, if he wants them guessed.
    func start(_ jobs: [Job], from session: CardSession, search: PlaceSearch? = nil) {
        guard !isRunning, session.isComplete, let card = session.card else { return }
        interrupted = nil
        (outcome, untold) = (nil, nil)
        self.session = session.id
        number += 1
        progress = Progress(card: session.name, total: jobs.count, totalBytes: jobs.reduce(0) { $0 + $1.size })
        let queue = session.queue
        work = Task { await run(jobs, card: card, queue: queue, search: search) }
    }

    /// What is on its way into the library still arrives; nothing else starts.
    func stop() {
        progress?.isStopping = true
        work?.cancel()
        ahead?.copies.cancel()
    }

    private func run(_ jobs: [Job], card: any Card, queue: CardQueue, search: PlaceSearch?) async {
        Awake.keep("import", true)
        defer { Awake.keep("import", false) }
        var failures: [Failure] = [], end = End.done, before: Int64 = 0, guesses = 0
        places = [:]
        do {
            try readJournal()
            if !isChecked { _ = await compare() }
            try journal.begin(card: card.name, total: jobs.count)
        } catch where Self.end(for: error) == .full { return finish(.full, failures) } catch { return finish(.refused("The list of earlier imports can’t be read, so photos might arrive twice. Try again in a moment."), failures) }

        if let search {
            // It was mostly done before he tapped. The photos matter more than their places.
            places = await search.places(within: .seconds(3))
            guessed.merge(places) { old, _ in old }
        }

        for (index, job) in jobs.enumerated() {
            let files = job.files, next = index + 1 < jobs.count ? jobs[index + 1] : nil
            do {
                try await bring(job, next: next, before: before, card: card, queue: queue)
                progress?.arrived += 1
                if journal.notes(job.key).first?.guess != nil { guesses += 1 }
            } catch {
                CardLog.shared.write("import of \(files.map { "." + $0.type }.joined(separator: "+")) ended: \(CardLog.describe(error))")
                // A pulled cable can look like a broken file for a moment, until iOS says so.
                if let error = error as? CardError, error != .disconnected, await Self.isGone(card) { end = .disconnected; break }
                if let stop = Self.end(for: error) { end = stop; break }
                failures.append(Failure(id: job.key, name: files[0].name, reason: Self.reason(error, files)))
            }
            // It was not needed after all.
            if ahead?.key == job.key { dropAhead() }
            before += job.size
            // The next one may be further.
            moved(to: before, in: number)
        }
        finish(end, failures, guesses)
    }

    private func finish(_ end: End, _ failures: [Failure], _ guesses: Int = 0) {
        guard let progress else { return }
        dropAhead()
        try? journal.end()
        try? FileManager.default.removeItem(at: folder)
        outcome = Outcome(end: end, card: progress.card, total: progress.total, arrived: progress.arrived, failures: failures, guessed: guesses)
        CardLog.shared.write("import: \(progress.arrived) of \(progress.total) arrived, \(end), \(failures.count) failed, \(guesses) with a guessed place")
        self.progress = nil
        work = nil
        (endedSession, session) = (session, nil)
        untold = outcome
        if outcome?.left == 0 { finishedWhole() }
    }

    static func isGone(_ card: any Card) async -> Bool {
        for _ in 0..<10 {
            if !card.isPresent { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return false
    }

    /// An earlier run may have got as far as the library without living to see it.
    private func arrivedBefore(_ job: Job) async throws -> Bool {
        let notes = journal.notes(job.key), present = await store.present(notes.map(\.asset))
        guard let entry = notes.first(where: { present.contains($0.asset) }) else { return false }
        try journal.adding(job.key, as: entry.asset, files: entry.files, isWhole: entry.isWhole, guess: entry.guess, isProof: entry.isProof)
        await settle(job.key, entry.asset)
        guard Self.files(of: entry).isSuperset(of: job.files.map(\.kind)) else { throw Unasked() }
        return true
    }

    private func bring(_ job: Job, next: Job?, before: Int64, card: any Card, queue: CardQueue) async throws {
        while true {
            try Task.checkCancellation()
            if job.shot.isUnread { throw CardError.unreadable(job.files[0].name) }
            await waitUntilActive()
            if try await arrivedBefore(job) { return }
            // Chosen before the app knew what is imported already.
            if !job.isAsked, !past(job.shot.id).isNew { throw Unasked() }
            // What was copied ahead had its room before that began.
            let ready = ahead?.key == job.key ? ahead : nil
            if ready == nil, freeSpace() <= job.size + Self.reserve { throw CocoaError(.fileWriteOutOfSpace) }
            // Of a shot that is tried again, the next one may be on its way already.
            if ready != nil { ahead = nil }
            let pauses = ready?.pauses ?? Foreground.shared.pauses
            do { return try await attempt(job, ready, next: next, before: before, card: card, queue: queue) } catch {
                // iOS cuts the connection of an app in the background. That says nothing about the file.
                guard Foreground.shared.pauses != pauses, !(error is CancellationError), Self.end(for: error) == nil else { throw error }
            }
        }
    }

    private func waitUntilActive() async {
        if !Foreground.shared.isActive { progress?.isPaused = true }
        await untilActive()
        progress?.isPaused = false
    }

    private func attempt(_ job: Job, _ ready: Ahead?, next: Job?, before: Int64, card: any Card, queue: CardQueue) async throws {
        let time = Foreground.shared.begin()
        defer { Foreground.shared.end(time) }
        let place = ready?.place ?? folder.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: place) }
        let copies: [ImportedFile]
        if let ready {
            // Stop ends it too.
            copies = try await withTaskCancellationHandler { try await ready.copies.value } onCancel: { ready.copies.cancel() }
        } else {
            copies = try await copy(job, to: place, before: before, card: card, queue: queue)
        }
        let shot = job.shot, guess = places[shot.id]
        // A guess never takes the place of what a file says itself.
        let isGuess = if guess == nil || shot.photo.coordinate != nil { false } else { await !OwnPlace.isIn(copies) }
        let spot = shot.photo.coordinate.map { PlaceGuess.Place(coordinate: $0, accuracy: 0) } ?? (isGuess ? guess : nil)
        // A camera without a time zone may have been hours off, so its moment is no proof.
        let isProof = shot.photo.coordinate != nil && shot.photo.zone != nil
        try Task.checkCancellation()
        if let next { copyAhead(next, during: job, before: before + job.size, card: card, queue: queue) }
        // Photos may have finished an import of the last run while this file was being copied.
        if try await arrivedBefore(job) { return }

        // From here on nothing stops half way: the photo is in the library or it is not.
        let journal = journal, id = job.key, kinds = Set(job.files.map(\.kind)), isWhole = job.isWhole
        let asset: String
        do { asset = try await store.add(copies, date: shot.dateToSet, place: spot) { try journal.adding(id, as: $0, files: kinds, isWhole: isWhole, guess: isGuess ? spot : nil, isProof: isProof) } } catch {
            // An error does not prove that the photo is missing. The library does.
            guard let entry = journal.notes(id).first, await store.present([entry.asset]).contains(entry.asset) else { throw error }
            return await settle(id, entry.asset)
        }
        guard await store.present([asset]).contains(asset) else { throw CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: "Photos took it but did not keep it."]) }
        await settle(id, asset)
    }

    private func copy(_ job: Job, to place: URL, before: Int64, card: any Card, queue: CardQueue) async throws -> [ImportedFile] {
        // One that was dropped at once must not make a folder that nobody removes.
        try Task.checkCancellation()
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        var copies: [ImportedFile] = [], start = before
        let number = number
        for file in job.files {
            let copy = place.appending(path: file.name), from = start
            try await queue.run("import " + file.path, .importing) {
                try await card.copy(file, to: copy) { done in Task { @MainActor in self.moved(to: from + min(done, file.size), in: number) } }
            }
            // A pulled card can end a file early without any error.
            let size = try FileManager.default.attributesOfItem(atPath: copy.path)[.size] as? Int64
            guard let size, file.isWhole(size) else { throw CardError.incomplete(file.name) }
            copies.append(ImportedFile(place: copy, file: file))
            start += file.size
        }
        return copies
    }

    private func moved(to bytes: Int64, in number: Int) {
        if number == self.number, let now = progress?.bytes, bytes > now { progress?.bytes = bytes }
    }

    // MARK: The next one

    /// The files of the shot whose turn comes next, on their way from the card. Whatever goes wrong with them
    /// is told when its turn comes, as if they had been copied then.
    private struct Ahead {
        let key: String
        let place: URL
        /// How often the app had gone to the background when this began.
        let pauses: Int
        let copies: Task<[ImportedFile], any Error>
    }

    /// Only for a shot that will surely be brought, and with room for both. Any other waits for its turn, where
    /// everything is asked.
    private func copyAhead(_ job: Job, during current: Job, before: Int64, card: any Card, queue: CardQueue) {
        guard ahead == nil, Foreground.shared.isActive, !job.shot.isUnread, job.key != current.key, journal.notes(job.key).isEmpty,
              job.isAsked || past(job.shot.id).isNew, freeSpace() > current.size + job.size + Self.reserve else { return }
        let place = folder.appending(path: UUID().uuidString)
        ahead = Ahead(key: job.key, place: place, pauses: Foreground.shared.pauses, copies: Task {
            let time = Foreground.shared.begin()
            defer { Foreground.shared.end(time) }
            return try await copy(job, to: place, before: before, card: card, queue: queue)
        })
    }

    private func dropAhead() {
        guard let ahead else { return }
        self.ahead = nil
        ahead.copies.cancel()
        // A camera may still write for a moment.
        Task { _ = await ahead.copies.result; try? FileManager.default.removeItem(at: ahead.place) }
    }

    // MARK: What went wrong

    private struct Unasked: LocalizedError { var errorDescription: String? { "Some of it was imported before. Open Import again to choose what to do." } }

    /// Troubles that would meet every shot after this one too.
    nonisolated static func end(for error: any Error) -> End? {
        if error is CancellationError { return .stopped }
        switch error as? CardError {
        case .disconnected: return .disconnected
        // It is still plugged in, and gives nothing out.
        case .closed(let why): return .refused(why)
        default: break
        }
        if (error as? CocoaError)?.code == .fileWriteOutOfSpace || (error as? POSIXError)?.code == .ENOSPC || (error as? PHPhotosError)?.code == .notEnoughSpace { return .full }
        switch (error as? PHPhotosError)?.code {
        case .accessUserDenied, .accessRestricted: return .refused("Louppe may not add to Photos. Allow it in Settings.")
        case .libraryVolumeOffline: return .refused("The Photos library is not available.")
        default: return nil
        }
    }

    static func reason(_ error: any Error, _ files: [CardFile]) -> String {
        switch (error as? PHPhotosError)?.code {
        case .invalidResource, .missingResource, .changeNotSupported:
            let kinds = files.map { $0.type.uppercased() }.joined(separator: " with ")
            return files.count > 1 ? "Photos does not accept this \(kinds) as one photo. Nothing of it was imported." : "Photos does not accept this \(kinds) file."
        case .some(let code): return "Photos did not add it (\(code.rawValue))."
        case nil: return error.localizedDescription
        }
    }
}

/// Keeps the screen on while something needs it.
@MainActor enum Awake {
    private static var reasons: Set<String> = []

    static func keep(_ reason: String, _ isOn: Bool) {
        if isOn { reasons.insert(reason) } else { reasons.remove(reason) }
        UIApplication.shared.isIdleTimerDisabled = !reasons.isEmpty
    }
}

/// Whether the app is at the front, and a little time to finish when it no longer is.
@MainActor final class Foreground {
    static let shared = Foreground()

    /// How often the app has gone to the background.
    private(set) var pauses = 0
    private(set) var isActive = UIApplication.shared.applicationState != .background
    private var waiting: [CheckedContinuation<Void, Never>] = []
    /// Nothing lies over the app and it is not on its way out. On the way out iOS waits for the main
    /// thread, which may need a lock that a question to Photos holds. After ten seconds it ends the app.
    /// So nothing that can wait asks Photos from the moment he begins to leave.
    private(set) var isInUse = UIApplication.shared.applicationState == .active
    private var untilUse: [CheckedContinuation<Void, Never>] = []

    private init() {
        NotificationCenter.default.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { self.isInUse = false }
        }
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                self.isInUse = true
                let waiting = self.untilUse
                self.untilUse = []
                for one in waiting { one.resume() }
            }
        }
        NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { self.isActive = false; self.pauses += 1 }
        }
        NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                self.isActive = true
                let waiting = self.waiting
                self.waiting = []
                for one in waiting { one.resume() }
            }
        }
    }

    func wait() async {
        if !isActive { await withCheckedContinuation { waiting.append($0) } }
    }

    /// Returns when the app is in use.
    func waitForUse() async {
        while !isInUse { await withCheckedContinuation { untilUse.append($0) } }
    }

    /// When the grid last moved, or another photo came into view.
    var moved = ContinuousClock.now - pause
    /// Longer than the time between two flicks or two swipes.
    private static let pause = Duration.milliseconds(400)

    /// Returns when nothing has moved for a moment.
    func waitForRest() async {
        while !Task.isCancelled {
            let left = Self.pause - (.now - moved)
            guard left > .zero else { return }
            try? await Task.sleep(for: left)
        }
    }

    /// For work that nobody waits for. It would otherwise take Photos and the processor from the pictures that
    /// are coming into view.
    func waitForUseAtRest() async {
        repeat {
            await waitForUse()
            await waitForRest()
        } while !isInUse && !Task.isCancelled
    }

    /// Repeats what failed only because the app had left the front, where cards give no answers.
    func unpaused<T: Sendable>(_ work: @Sendable () async throws -> T) async throws -> T {
        while true {
            let before = pauses
            do { return try await work() } catch {
                if pauses == before || error is CancellationError || (error as? CardError) == .disconnected { throw error }
                await wait()
            }
        }
    }

    /// The shot underway may finish after the app has left the front.
    final class Time { var task = UIBackgroundTaskIdentifier.invalid }

    func begin() -> Time {
        let time = Time()
        time.task = UIApplication.shared.beginBackgroundTask(withName: "Import") { [weak self] in self?.release(time) }
        return time
    }

    func end(_ time: Time) { release(time) }

    private func release(_ time: Time) {
        guard time.task != .invalid else { return }
        UIApplication.shared.endBackgroundTask(time.task)
        time.task = .invalid
    }
}
