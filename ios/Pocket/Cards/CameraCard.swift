import Foundation
import UIKit

/// A camera or card reader as a card: its list, its session with the app, and what happens when one
/// of them breaks off.
final class CameraCard: Card, @unchecked Sendable {
    let name: String
    /// A camera on a cable speaks PTP. Everything else is a disk of some kind.
    let isCamera: Bool
    var isPresent: Bool { !lock.withLock { isGone } }
    let isFolder = false

    /// How long the app waits for a device, in seconds.
    struct Patience: Sendable {
        /// For an answer to a new session.
        var session = 30.0
        /// For the list of files to be complete again in a session that was opened once more.
        var relist = 15.0
        /// For the news that the device is gone or its session closed, once a request has failed.
        var news = 2.0
        var answer = 30.0
        var address = 5.0
    }

    private let device: any CameraDevice
    private let patience: Patience
    private let log = CardLog.shared
    private let lock = NSLock()
    // Everything below is touched only under the lock.
    private var items: [String: any CameraItem] = [:]
    private var files: [String: CardFile] = [:]
    /// Items and paths met in this session.
    private var met: Set<ObjectIdentifier> = []
    private var taken: Set<String> = []
    private var listing: AsyncThrowingStream<[CardFile], any Error>.Continuation?
    private var isReady = false
    private var isGone = false
    /// The list was complete once.
    private var wasListed = false
    /// The session was lost and could not be opened again, and why.
    private var lost: String?
    /// Counts the sessions asked for, so that waiting for one never ends another.
    private var attempt = 0
    /// Whether files have addresses here, once that is known.
    private var hasAddresses: Bool?
    private var addresses: [String: URL] = [:]
    private var asked: Set<ObjectIdentifier> = []

    init(name: String, isCamera: Bool, _ device: any CameraDevice, patience: Patience = Patience()) {
        (self.name, self.isCamera, self.device, self.patience) = (name, isCamera, device, patience)
    }

    /// Unplugged. Whatever still waits sees it.
    func gone() {
        lock.withLock { isGone = true }
        end(CardError.disconnected)
    }

    func close() {
        gone()
        nonisolated(unsafe) let device = device
        DispatchQueue.main.async { device.close() }
    }

    // MARK: The session

    /// Opens a session, unless there is one.
    @MainActor private func open() {
        guard isPresent, !device.hasSession else { return }
        let number = lock.withLock { attempt += 1; return attempt }
        device.openSession()
        after(patience.session, number) { [self] in
            if !device.hasSession { lose("It does not answer. Unplug it, unlock this \(UIDevice.current.model), and plug it in again.") }
        }
    }

    /// Does something later, if nothing else has happened to the session by then.
    @MainActor private func after(_ seconds: Double, _ number: Int, _ work: @escaping @MainActor () -> Void) {
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard let self, isPresent, lock.withLock({ attempt }) == number else { return }
            work()
        }
    }

    private func lose(_ why: String) {
        lock.withLock { (lost, attempt) = (why, attempt + 1) }
        end(CardError.closed(why))
    }

    @MainActor func opened(_ error: (any Error)?) {
        guard let error else {
            log.write("session open")
            let (number, isKnown) = lock.withLock { lost = nil; return (attempt, wasListed && listing == nil) }
            // Some devices may not list their files a second time.
            if isKnown { after(patience.relist, number) { [self] in if device.hasSession, !lock.withLock({ isReady }) { ready() } } }
            return
        }
        log.write("session failed: \(CardLog.describe(error))")
        switch (error as NSError).code {
        case -9943: lose("It is locked. Unlock it, tap Trust if it asks, and try again.")
        case -21343: lose("iOS does not let Louppe Pocket open it.")
        default: lose("It can’t be opened. Unplug it and plug it in again.")
        }
    }

    @MainActor func closed(_ error: (any Error)?) {
        log.write("session closed" + (error.map { ": " + CardLog.describe($0) } ?? ""))
        let (isListing, isOver) = lock.withLock {
            // Items and addresses belong to the session that is over.
            (isReady, met, taken, addresses) = (false, [], [], [:])
            attempt += 1
            return (listing != nil, isGone || lost != nil)
        }
        if isOver { return }
        if isListing { return lose("It closed the connection. Try again, or unplug it and plug it in again.") }
        // It is still plugged in. Requests underway wait until it is ready again.
        Task { @MainActor in
            await Foreground.shared.wait()
            log.write("opening the session again")
            open()
        }
    }

    @MainActor func locked() {
        log.write("locked")
        if lock.withLock({ listing != nil }) { lose("It is locked. Unlock it, tap Trust if it asks, and try again.") }
    }

    // MARK: Listing

    func list() -> AsyncThrowingStream<[CardFile], any Error> {
        let (stream, continuation) = AsyncThrowingStream.makeStream(of: [CardFile].self)
        let earlier = lock.withLock {
            defer { listing = continuation }
            (met, taken, lost) = ([], [], nil)
            return listing
        }
        earlier?.finish(throwing: CancellationError())
        DispatchQueue.main.async { [self] in
            if !isPresent { return end(CardError.disconnected) }
            if lock.withLock({ isReady }) { return ready() }
            open()
        }
        return stream
    }

    private func end(_ error: (any Error)?) {
        let listing = lock.withLock { defer { self.listing = nil }; return self.listing }
        listing?.finish(throwing: error)
    }

    /// The list is complete. Pairs may have shown only one of their files until now.
    @MainActor func ready() {
        added(device.items)
        lock.withLock { (isReady, wasListed, lost) = (true, true, nil) }
        end(nil)
    }

    @MainActor func added(_ items: [any CameraItem]) {
        var found: [CardFile] = []
        for item in items {
            lock.withLock {
                guard !met.contains(ObjectIdentifier(item)), let file = place(item) else { return }
                met.insert(ObjectIdentifier(item))
                taken.insert(file.path)
                self.items[file.path] = item
                files[file.path] = file
                found.append(file)
            }
        }
        if !found.isEmpty { _ = lock.withLock { listing }?.yield(found) }
    }

    /// The file under a path of its own. A camera with two cards may name a file of each alike, and
    /// after the session was opened again a path must still mean the same file.
    private func place(_ item: any CameraItem) -> CardFile? {
        for number in 1...9 {
            guard let file = CardFile(path: (number == 1 ? "" : "Card \(number)/") + item.place, size: item.length, modified: item.changed) else { return nil }
            if !taken.contains(file.path), files[file.path] == nil || files[file.path] == file { return file }
        }
        return nil
    }

    // MARK: Reading

    private func item(_ file: CardFile) throws -> any CameraItem {
        try lock.withLock {
            if isGone { throw CardError.disconnected }
            if let lost { throw CardError.closed(lost) }
            guard let item = items[file.path] else { throw CardError.unreadable(file.name) }
            return item
        }
    }

    /// Waits for the list to be complete, or for the news that it never will be. Stop ends it too.
    private func untilReady() async throws {
        while lock.withLock({ !isReady && !isGone && lost == nil }) { try await Task.sleep(for: .milliseconds(50)) }
    }

    /// A request may fail for the state of the connection alone: the camera still lists its files, or
    /// its session closed and is being opened again. Then it is made once more when that is over.
    private func patiently<T>(_ file: CardFile, _ work: () async throws -> T) async throws -> T {
        let (wasReady, session) = lock.withLock { (isReady, attempt) }
        do { return try await work() } catch {
            if error is CancellationError { throw error }
            let isBroken = Self.isBroken(error)
            if isBroken {
                let end = ContinuousClock.now + .seconds(patience.news)
                while ContinuousClock.now < end, lock.withLock({ isReady && !isGone }) { try await Task.sleep(for: .milliseconds(50)) }
            }
            guard isBroken || !wasReady || lock.withLock({ attempt }) != session else { throw plain(error, file) }
            try await untilReady()
            do { return try await work() } catch { throw plain(error, file) }
        }
    }

    /// Driver gone, session closed, ejected; communication lost, no device, device not open; no session.
    private static func isBroken(_ error: any Error) -> Bool { [-21350, -21349, -21348, -9900, -9901, -9902, -9958].contains((error as NSError).code) }

    /// ImageCaptureCore’s own numbers say little to anyone.
    private func plain(_ error: any Error, _ file: CardFile) -> any Error {
        if error is CancellationError { return error }
        let (isGone, lost) = lock.withLock { (self.isGone, self.lost) }
        if isGone { return CardError.disconnected }
        if let lost { return CardError.closed(lost) }
        if error is CardError || error is CocoaError || error is POSIXError { return error }
        log.write("ImageCaptureCore: \(CardLog.describe(error))")
        // It is still plugged in, so “disconnected” would be wrong.
        if Self.isBroken(error) { return CardError.closed("\(name) stopped answering. Unplug it and plug it in again.") }
        return CardError.unreadable(file.name)
    }

    /// Card readers give out an address for each file, and reading there is many times faster.
    /// Whether this one does is found out with the first file.
    func address(of file: CardFile) async throws -> URL? { try await patiently(file) { try await located(file) } }

    private func located(_ file: CardFile) async throws -> URL? {
        let item = try item(file)
        if lock.withLock({ hasAddresses }) == false { return nil }
        if let known = lock.withLock({ addresses[file.path] }) { return known }
        do {
            let url: URL = try await withCheckedThrowingContinuation { continuation in
                let once = Answer<URL>(continuation)
                item.fetchAddress { url, error in
                    if let url { once.succeed(url) } else { once.fail(error ?? CardError.unreadable(file.name)) }
                }
                once.expire(after: patience.address)
            }
            let isFirst = lock.withLock { defer { hasAddresses = true; if isReady { addresses[file.path] = url } }; return hasAddresses == nil }
            if isFirst { log.write("files have addresses") }
            return url
        } catch {
            let isFirst = lock.withLock { hasAddresses == nil }
            if isFirst, !Self.isBroken(error), lock.withLock({ isReady }) { lock.withLock { hasAddresses = false } }
            if isFirst { log.write("no address for a file: \(CardLog.describe(error))") }
            if Self.isBroken(error) || lock.withLock({ hasAddresses }) == true { throw error }
            return nil
        }
    }

    /// Opens the file at its address for as long as the work takes. Nil when there is no address.
    private func opened<T>(_ file: CardFile, _ work: (Int32) async throws -> T) async throws -> T? {
        guard let url = try await located(file) else { return nil }
        let isScoped = url.startAccessingSecurityScopedResource()
        defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
        let handle = Darwin.open(url.path, O_RDONLY)
        guard handle >= 0 else {
            log.write("open failed with errno \(errno), scope \(isScoped)")
            throw CardError.unreadable(file.name)
        }
        defer { Darwin.close(handle) }
        return try await work(handle)
    }

    func read(_ file: CardFile, at offset: Int64, count: Int) async throws -> Data {
        try await patiently(file) {
            if let data = try await opened(file, { handle in
                var data = Data(count: count)
                let got = data.withUnsafeMutableBytes { pread(handle, $0.baseAddress!, count, offset) }
                guard got == count else { throw got < 0 ? CardError.unreadable(file.name) : CardError.incomplete(file.name) }
                return data
            }) { return data }
            let item = try item(file)
            let data: Data = try await withCheckedThrowingContinuation { continuation in
                let once = Answer<Data>(continuation)
                item.read(at: offset, count: count) { data, error in
                    if let error { once.fail(error) } else { once.succeed(data ?? Data()) }
                }
                once.expire(after: patience.answer)
            }
            // Too large a read is answered with nothing, and without an error.
            guard data.count == count else { throw CardError.incomplete(file.name) }
            return data
        }
    }

    func copy(_ file: CardFile, to place: URL, progress: @escaping @Sendable (Int64) -> Void) async throws {
        // An import is worth another try with a device that could not be opened before.
        let wasLost = lock.withLock { defer { if listing == nil { lost = nil } }; return lost != nil && listing == nil }
        if wasLost { await open() }
        try await patiently(file) {
            // What a first try has left on this device.
            if FileManager.default.fileExists(atPath: place.path) { try FileManager.default.removeItem(at: place) }
            if try await opened(file, { handle in
                try await FileCopy.run(to: place, next: { buffer in
                    let got = Darwin.read(handle, buffer.baseAddress, buffer.count)
                    if got < 0 { throw CardError.unreadable(file.name) }
                    return got
                }, progress: progress)
                return true
            }) != nil { return }
            try await download(file, to: place, progress: progress)
        }
    }

    private func download(_ file: CardFile, to place: URL, progress: @escaping @Sendable (Int64) -> Void) async throws {
        let item = try item(file), folder = place.deletingLastPathComponent(), running = Running()
        let watch = Task {
            // Seconds that count only while the app runs: in the background the camera is silent by design.
            var last = -1.0, still = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                let part = running.progress?.fractionCompleted ?? 0
                progress(Int64(part * Double(file.size)))
                still = part == last ? still + 1 : 0
                last = part
                if Double(still) / 4 > patience.answer { running.stall(); return }
            }
        }
        defer { watch.cancel() }
        let saved: String = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let once = Answer<String>(continuation)
                running.stalled = { once.fail(CardError.incomplete(file.name)) }
                running.progress = item.save(to: place) { name, error in
                    if let error { once.fail(error) } else { once.succeed(name ?? "") }
                }
            }
        } onCancel: { running.progress?.cancel() }
        try Task.checkCancellation()
        // The answer is a name on some versions of iOS and a whole path on others.
        let found = folder.appending(path: (saved as NSString).lastPathComponent)
        if found.lastPathComponent != place.lastPathComponent, FileManager.default.fileExists(atPath: found.path) { try FileManager.default.moveItem(at: found, to: place) }
        guard FileManager.default.fileExists(atPath: place.path) else {
            log.write("download answered “\((saved as NSString).lastPathComponent)” and left no file")
            throw CardError.unreadable(file.name)
        }
        progress(file.size)
    }

    func thumbnail(of file: CardFile, side: Int) async throws -> Data? {
        try await patiently(file) {
            let item = try item(file)
            // The device asks back before it fetches one.
            _ = lock.withLock { asked.insert(ObjectIdentifier(item)) }
            return try await withCheckedThrowingContinuation { continuation in
                let once = Answer<Data?>(continuation)
                item.fetchThumbnail { data, error in
                    if let data { once.succeed(data) } else { once.fail(error ?? CardError.unreadable(file.name)) }
                }
                once.expire(after: patience.answer)
            }
        }
    }

    func wantsThumbnail(_ item: AnyObject) -> Bool { lock.withLock { asked.contains(ObjectIdentifier(item)) } }

    /// Resumes exactly once, whichever comes first: the answer, or the end of patience.
    private final class Answer<T: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<T, any Error>?
        init(_ continuation: CheckedContinuation<T, any Error>) { self.continuation = continuation }
        private func take() -> CheckedContinuation<T, any Error>? { lock.withLock { defer { continuation = nil }; return continuation } }
        func succeed(_ value: T) { take()?.resume(returning: value) }
        func fail(_ error: any Error) { take()?.resume(throwing: error) }
        func expire(after seconds: Double) {
            DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { self.fail(URLError(.timedOut)) }
        }
    }

    private final class Running: @unchecked Sendable {
        private let lock = NSLock()
        private var held: Progress?
        var stalled: @Sendable () -> Void = {}
        var progress: Progress? {
            get { lock.withLock { held } }
            set { lock.withLock { held = newValue } }
        }
        func stall() { progress?.cancel(); stalled() }
    }
}
