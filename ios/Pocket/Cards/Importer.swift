import Foundation
import Observation
import Photos
import UIKit

/// Brings shots from a card into the Photos library, one after another in the order given. A shot
/// counts as arrived only when it was seen in the library.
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
    }

    struct Failure: Equatable, Identifiable { var id: String; var name: String; var reason: String }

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
        var left: Int { total - arrived }
    }

    private(set) var progress: Progress?
    private(set) var outcome: Outcome?
    /// Shots seen in the library, by their names on the card.
    private(set) var imported: [String: String] = [:]
    /// An import that the end of the app cut short, until it has been read.
    private(set) var interrupted: Outcome?

    var isRunning: Bool { progress != nil }

    /// Told of every shot that arrived. Answers whether its mark is safely on disk.
    @ObservationIgnored var arrived: (_ shot: String, _ asset: String) async -> Bool = { _, _ in true }
    /// Returns when the app is at the front.
    @ObservationIgnored var untilActive: () async -> Void = { await Foreground.shared.wait() }
    @ObservationIgnored var freeSpace: () -> Int64 = { Importer.freeSpace }

    @ObservationIgnored private let journal: ImportJournal
    @ObservationIgnored private let store: any PhotoStore
    @ObservationIgnored private let folder: URL
    @ObservationIgnored private var work: Task<Void, Never>?
    /// The card of the import underway, and that of the last one.
    private var session: String?
    private var endedSession: String?
    @ObservationIgnored private var isJournalRead = false

    init(journal: ImportJournal = .standard, store: any PhotoStore = PhotosStore(), folder: URL = URL.temporaryDirectory.appending(path: "import")) {
        (self.journal, self.store, self.folder) = (journal, store, folder)
        // Whatever an earlier import left behind half read.
        try? FileManager.default.removeItem(at: folder)
    }

    func isBusy(with session: CardSession) -> Bool { isRunning && self.session == session.id }

    /// What the sheet of one card shows. An import from another card is not its business.
    func progress(of session: CardSession) -> Progress? { isBusy(with: session) ? progress : nil }
    func outcome(of session: CardSession) -> Outcome? { endedSession == session.id ? outcome : nil }

    static var freeSpace: Int64 {
        (try? URL.homeDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage) ?? 0
    }

    /// Kept free for the phone itself.
    static let reserve: Int64 = 200 << 20

    static func bytes(_ shots: [CardPhoto], _ parts: ImportParts) -> Int64 { shots.reduce(0) { $0 + $1.files(parts).reduce(0) { $0 + $1.size } } }

    // MARK: What is there already

    /// Reads the journal and holds it against the library, which may have changed since.
    func refresh() async {
        do {
            if !isJournalRead { try journal.load(); isJournalRead = true }
        } catch { return }
        let entries = journal.entries
        let present = await store.present(entries.values.map(\.asset))
        // An import that started meanwhile knows better.
        guard !isRunning else { return }
        for (shot, entry) in entries where !entry.isDone && present.contains(entry.asset) { await settle(shot, entry.asset) }
        guard !isRunning else { return }
        imported = entries.compactMapValues { present.contains($0.asset) ? $0.asset : nil }
        if outcome == nil, let run = journal.run, !run.hasEnded {
            let arrived = run.shots.count { imported[$0] != nil }
            // Closed after the last photo: nothing was cut short.
            if arrived == run.total { try? journal.end() } else { interrupted = Outcome(end: .stopped, card: run.card, total: run.total, arrived: arrived, failures: []) }
        }
    }

    /// The photo is in the library: its mark goes with it, and only then is the shot done.
    private func settle(_ shot: String, _ asset: String) async {
        // Without this line, the next start finds the photo by its name and gets here again.
        if await arrived(shot, asset) { try? journal.done(shot) }
        imported[shot] = asset
    }

    func rename(_ names: [String: String]) { try? journal.rename(names) }

    func readInterruption() {
        interrupted = nil
        try? journal.end()
    }

    /// The outcome was read.
    func close(_ session: CardSession) { if endedSession == session.id { outcome = nil } }

    // MARK: Importing

    func start(_ shots: [CardPhoto], parts: ImportParts, from session: CardSession) {
        guard !isRunning, let card = session.card else { return }
        let open = shots.filter { imported[$0.id] == nil }
        interrupted = nil
        outcome = nil
        self.session = session.id
        progress = Progress(card: session.name, total: open.count, totalBytes: Self.bytes(open, parts))
        let queue = session.queue
        work = Task { await run(open, parts: parts, card: card, queue: queue) }
    }

    /// What is on its way into the library still arrives; nothing else starts.
    func stop() { work?.cancel() }

    private func run(_ shots: [CardPhoto], parts: ImportParts, card: any Card, queue: CardQueue) async {
        UIApplication.shared.isIdleTimerDisabled = true
        defer { UIApplication.shared.isIdleTimerDisabled = false }
        var failures: [Failure] = [], end = End.done, before: Int64 = 0
        do {
            if !isJournalRead { try journal.load(); isJournalRead = true }
            try journal.begin(card: card.name, total: shots.count)
        } catch where Self.end(for: error) == .full { return finish(.full, failures) } catch { return finish(.refused("The list of earlier imports can’t be read, so photos might arrive twice. Try again in a moment."), failures) }

        for shot in shots {
            let files = shot.files(parts), size = files.reduce(0) { $0 + $1.size }
            do {
                try await bring(shot, files, size, before: before, card: card, queue: queue)
                progress?.arrived += 1
            } catch {
                CardLog.shared.write("import of \(files.map { "." + $0.type }.joined(separator: "+")) ended: \(CardLog.describe(error))")
                if let stop = Self.end(for: error) { end = stop; break }
                // A pulled cable can look like a broken file for a moment, until iOS says so.
                if error is CardError, await isGone(card) { end = .disconnected; break }
                failures.append(Failure(id: shot.id, name: files[0].name, reason: Self.reason(error, files)))
            }
            before += size
            progress?.bytes = before
        }
        finish(end, failures)
    }

    private func finish(_ end: End, _ failures: [Failure]) {
        guard let progress else { return }
        try? journal.end()
        try? FileManager.default.removeItem(at: folder)
        outcome = Outcome(end: end, card: progress.card, total: progress.total, arrived: progress.arrived, failures: failures)
        CardLog.shared.write("import: \(progress.arrived) of \(progress.total) arrived, \(end), \(failures.count) failed")
        self.progress = nil
        work = nil
        (endedSession, session) = (session, nil)
    }

    private func isGone(_ card: any Card) async -> Bool {
        for _ in 0..<10 {
            if !card.isPresent { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return false
    }

    private func bring(_ shot: CardPhoto, _ files: [CardFile], _ size: Int64, before: Int64, card: any Card, queue: CardQueue) async throws {
        while true {
            try Task.checkCancellation()
            if shot.isUnread { throw CardError.unreadable(files[0].name) }
            await waitUntilActive()
            // An earlier run may have got this far without living to see it.
            if let entry = journal.entries[shot.id], await store.present([entry.asset]).contains(entry.asset) {
                try journal.adding(shot.id, as: entry.asset)
                return await settle(shot.id, entry.asset)
            }
            guard freeSpace() > size + Self.reserve else { throw CocoaError(.fileWriteOutOfSpace) }
            let pauses = Foreground.shared.pauses
            do { return try await attempt(shot, files, before: before, card: card, queue: queue) } catch {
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

    private func attempt(_ shot: CardPhoto, _ files: [CardFile], before: Int64, card: any Card, queue: CardQueue) async throws {
        let time = Foreground.shared.begin()
        defer { Foreground.shared.end(time) }
        let place = folder.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: place) }

        var copies: [ImportedFile] = [], start = before
        for file in files {
            let copy = place.appending(path: file.name), from = start
            try await queue.run("import " + file.path, .importing) {
                try await card.copy(file, to: copy) { done in Task { @MainActor in self.moved(to: from + min(done, file.size)) } }
            }
            // A pulled card can end a file early without any error.
            let size = try FileManager.default.attributesOfItem(atPath: copy.path)[.size] as? Int64
            guard size == file.size else { throw CardError.incomplete(file.name) }
            copies.append(ImportedFile(place: copy, file: file))
            start += file.size
        }
        try Task.checkCancellation()

        // From here on nothing stops half way: the photo is in the library or it is not.
        let journal = journal, id = shot.id
        let asset: String
        do { asset = try await store.add(copies, date: shot.dateToSet, place: shot.photo.coordinate) { try journal.adding(id, as: $0) } } catch {
            // An error does not prove that the photo is missing. The library does.
            guard let entry = journal.entries[id], await store.present([entry.asset]).contains(entry.asset) else { throw error }
            return await settle(id, entry.asset)
        }
        guard await store.present([asset]).contains(asset) else { throw CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: "Photos took it but did not keep it."]) }
        await settle(id, asset)
    }

    private func moved(to bytes: Int64) {
        if let now = progress?.bytes, bytes > now { progress?.bytes = bytes }
    }

    // MARK: What went wrong

    /// Troubles that would meet every shot after this one too.
    static func end(for error: any Error) -> End? {
        if error is CancellationError { return .stopped }
        if (error as? CardError) == .disconnected { return .disconnected }
        if (error as? CocoaError)?.code == .fileWriteOutOfSpace || (error as? POSIXError)?.code == .ENOSPC || (error as? PHPhotosError)?.code == .notEnoughSpace { return .full }
        switch (error as? PHPhotosError)?.code {
        case .accessUserDenied, .accessRestricted: return .refused("Louppe Pocket may not add to Photos. Allow it in Settings.")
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

/// Whether the app is at the front, and a little time to finish when it no longer is.
@MainActor final class Foreground {
    static let shared = Foreground()

    /// How often the app has gone to the background.
    private(set) var pauses = 0
    private(set) var isActive = UIApplication.shared.applicationState != .background
    private var waiting: [CheckedContinuation<Void, Never>] = []

    private init() {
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
