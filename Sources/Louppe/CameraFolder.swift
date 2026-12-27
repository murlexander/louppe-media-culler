import Foundation

/// A connected camera, opened as a folder.
///
/// Nothing on the Mac can open a file on a camera, so each one has a stand-in in a folder of Louppe's
/// own: its name, size and date, but no content and no permission to read it. Scanning, rating,
/// filters and sorting work on that folder as on any other, and ratings stay in it for the next time.
/// Stand-ins never change, since a changed file is a different photo to the rest of the app.
///
/// Who needs the content asks `readable` for a file to read instead. It brings the parts of the photo
/// that are needed, one request at a time and the photo on screen first, into a store that is emptied
/// when the folder closes. A reader that forgets to ask fails, and never sees an empty photo.
final class CameraFolder: @unchecked Sendable {
    typealias Need = CameraFileLayout.Need

    /// Something to read: the photo itself, or a file that holds only the parts asked for.
    struct Readable {
        let url: URL
        let isWhole: Bool
    }

    /// Parts of 1 MB take almost twice as long, and some Canon cameras don't give 5 MB at once.
    static let chunk: Int64 = 4 << 20
    private static let block: Int64 = 128 << 10

    let url: URL
    private let prefix: String
    private let store: URL
    private let capacity: Int64
    private let condition = NSCondition()
    private let queue = DispatchQueue(label: "louppe.camera", qos: .userInitiated)
    private var files: [String: Stored]
    private var requests: [Request] = []
    private var order = 0
    private var isReading = false
    private var isClosed = false
    private var isConnected = true
    private var readsParts = true
    private var hasReadPart = false
    private var storedBytes: Int64 = 0
    /// Since the camera was last listed.
    private var deleted: Set<URL> = []
    /// What this camera showed: "jpg>raf" means that a RAF stays when its JPG is deleted.
    private var staying: Set<String> = []
    /// Files on the camera that the folder can't show.
    private var hidden: [String] = []
    /// Told when the camera stops answering or is gone.
    var failed: (@Sendable (CameraError) -> Void)?

    private final class Stored {
        var file: any CameraFile
        let url: URL
        var blocks: [Bool]
        var missing: Int
        var ready: Need?
        /// Needs the whole file, whatever is asked for.
        var hasNoParts = false
        var isCounted = false
        var lastUse = ContinuousClock.now

        init(_ file: any CameraFile, url: URL) {
            self.file = file
            self.url = url
            blocks = Array(repeating: false, count: Int((file.size + CameraFolder.block - 1) / CameraFolder.block))
            missing = blocks.count
        }
    }

    private final class Request {
        let stored: Stored
        let blocks: Range<Int>
        let priority: Int
        let order: Int
        var failure: (any Error)?

        init(_ stored: Stored, blocks: Range<Int>, priority: Int, order: Int) {
            self.stored = stored
            self.blocks = blocks
            self.priority = priority
            self.order = order
        }
        var next: Int? { blocks.first { !stored.blocks[$0] } }
    }

    init(url: URL, store: URL, files: [String: any CameraFile], hidden: [String] = [], capacity: Int64? = nil) throws {
        self.url = url
        self.hidden = hidden
        prefix = url.standardizedFileURL.path + "/"
        self.store = store
        self.capacity = capacity ?? min(40 << 30, max(1 << 30, (ExportDestinationValidator.availableCapacity(at: store.deletingLastPathComponent()) ?? 0) / 2))
        self.files = files.reduce(into: [:]) { $0[$1.key] = Stored($1.value, url: store.appendingPathComponent($1.key)) }
        try? FileManager.default.removeItem(at: store)
        try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        makeFolders(for: files.keys)
    }

    // MARK: Open folders

    private static let lock = NSLock()
    private nonisolated(unsafe) static var opened: [CameraFolder] = []

    /// Nil for a file that isn't on a camera.
    static func containing(_ url: URL) -> CameraFolder? {
        let opened = lock.withLock { opened }
        guard !opened.isEmpty else { return nil }
        let path = url.standardizedFileURL.path
        return opened.first { path.hasPrefix($0.prefix) }
    }

    var isEmpty: Bool { condition.withLock { files.isEmpty } }

    /// After the camera was listed again. What was read before stays, for the files that are still there.
    func update(_ listed: [String: any CameraFile], hidden: [String] = []) {
        condition.withLock {
            self.hidden = hidden
            var updated: [String: Stored] = [:]
            for (place, file) in listed {
                // Without a date, nothing tells two uncompressed photos of one name apart.
                if let stored = files[place], stored.file.size == file.size, let date = file.modified, stored.file.modified == date {
                    stored.file = file
                    updated[place] = stored
                } else {
                    if let stored = files[place] { storedBytes -= Int64(stored.blocks.count - stored.missing) * Self.block }
                    unlink(store.appendingPathComponent(place).path)
                    updated[place] = Stored(file, url: store.appendingPathComponent(place))
                }
            }
            files = updated
            deleted = []
            isConnected = true
        }
        makeFolders(for: listed.keys)
    }

    private func makeFolders(for places: some Sequence<String>) {
        for folder in Set(places.map { store.appendingPathComponent($0).deletingLastPathComponent() }) {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
    }

    func register() { Self.lock.withLock { Self.opened.append(self) } }

    /// Waiting readers fail, and what was read from the camera leaves the Mac.
    func close() {
        Self.lock.withLock { Self.opened.removeAll { $0 === self } }
        condition.withLock {
            isClosed = true
            fail(requests, CancellationError())
        }
        queue.async { [store] in try? FileManager.default.removeItem(at: store) }
    }

    // MARK: Reading

    /// The file to read instead of `url`, itself unless it is on a camera. Waits for the camera, so never
    /// call it on the main thread.
    static func readable(_ url: URL, _ need: Need = .whole, isCancelled: () -> Bool = { false }) throws -> Readable {
        guard let folder = containing(url) else { return Readable(url: url, isWhole: true) }
        return try folder.readable(url, need, isCancelled: isCancelled)
    }

    /// Runs `body` on the parts that suffice for most photos, and once more on the whole file when it
    /// answers nil to that.
    static func read<Result>(_ url: URL, _ need: Need, isCancelled: () -> Bool = { false }, _ body: (Readable) -> Result?) -> Result? {
        guard let file = try? readable(url, need, isCancelled: isCancelled) else { return nil }
        if let result = body(file) { return result }
        guard !file.isWhole, let whole = try? readable(url, isCancelled: isCancelled) else { return nil }
        return body(whole)
    }

    private func readable(_ url: URL, _ need: Need, isCancelled: () -> Bool) throws -> Readable {
        guard let stored = stored(url) else { return Readable(url: url, isWhole: true) }
        let format = url.pathExtension.lowercased(), size = stored.file.size
        let (isWhole, isReady, hasNoParts) = condition.withLock {
            stored.lastUse = .now
            return (stored.missing == 0, stored.ready.map { $0 >= need } ?? false, stored.hasNoParts || !readsParts)
        }
        if isWhole { return Readable(url: stored.url, isWhole: true) }
        if isReady { return Readable(url: stored.url, isWhole: false) }
        if need != .whole, !hasNoParts {
            let suffices = try withoutActuallyEscaping(isCancelled) { isCancelled in
                try CameraFileLayout.load(need, format: format, size: size) { try self.bytes($0, of: stored, isCancelled: isCancelled) }
            }
            if suffices {
                condition.withLock { stored.ready = max(stored.ready ?? need, need) }
                return Readable(url: stored.url, isWhole: condition.withLock { stored.missing == 0 })
            }
            if need == .details { condition.withLock { stored.hasNoParts = true } }
        }
        try fetch(0..<size, of: stored, priority: Self.priority, isCancelled: isCancelled)
        return Readable(url: stored.url, isWhole: true)
    }

    /// Part of a file, for players that ask for what they need.
    func bytes(_ range: Range<Int64>, of url: URL, priority: Int, isCancelled: () -> Bool = { false }) throws -> Data {
        guard let stored = stored(url), range.lowerBound >= 0, range.upperBound <= stored.file.size else { throw CameraError.incomplete }
        try fetch(range, of: stored, priority: priority, isCancelled: isCancelled)
        return try read(range, of: stored)
    }

    func size(of url: URL) -> Int64? { stored(url)?.file.size }

    /// A whole file in parts, for Export.
    func copy(_ url: URL, write: (Data) throws -> Void) throws {
        guard let stored = stored(url) else { throw CameraError.incomplete }
        var offset: Int64 = 0
        while offset < stored.file.size {
            let end = min(offset + Self.chunk, stored.file.size)
            try write(try bytes(offset..<end, of: stored, isCancelled: { false }))
            offset = end
        }
    }

    /// A copy with the photo's own date, safely on disk.
    func save(_ url: URL, to copy: URL) throws {
        let descriptor = open(copy.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o644)
        guard descriptor >= 0 else { throw Self.posixError }
        defer { Darwin.close(descriptor) }
        var offset: Int64 = 0
        try self.copy(url) {
            try Self.write($0, to: descriptor, at: offset)
            offset += Int64($0.count)
        }
        if let date = stored(url)?.file.modified {
            let time = timespec(tv_sec: Int(date.timeIntervalSince1970.rounded(.down)), tv_nsec: 0)
            futimens(descriptor, [time, time])
        }
        guard fcntl(descriptor, F_FULLFSYNC) == 0 || fsync(descriptor) == 0 else { throw Self.posixError }
    }

    // MARK: Deleting

    /// Told before anything is copied.
    func requireDeletable(_ urls: [URL]) throws {
        let files = try urls.map { url in
            guard let stored = stored(url) else { throw CameraError.incomplete }
            return stored
        }
        guard condition.withLock({ isConnected }) else { throw CameraError.disconnected }
        for stored in files {
            if stored.file.isLocked { throw CameraError.protected(stored.file.name) }
            // What Louppe can't show, such as a voice memo, it can't keep safe either.
            let stem = (stored.file.name as NSString).deletingPathExtension.lowercased()
            if let partner = condition.withLock({ hidden.first { ($0 as NSString).deletingPathExtension.lowercased() == stem } }) {
                throw CameraError.tied(stored.file.name, partner)
            }
            let place = stored.url.deletingLastPathComponent()
            // A thumbnail the camera made for a clip is no loss.
            for name in stored.file.companions where !name.lowercased().hasSuffix(".thm") {
                let companion = place.appendingPathComponent(name)
                guard condition.withLock({ self.files.values.contains { $0.url == companion } || deleted.contains(companion) }) else {
                    throw CameraError.tied(stored.file.name, name)
                }
            }
        }
    }

    /// A file that shares its name with others that are about to go, and is meant to stay.
    struct Partner {
        let url: URL
        /// What it shows if it does stay, such as "jpg>raf". Files on two cards show nothing about each other.
        fileprivate let shows: Set<String>
    }

    /// Those that need a copy first, such as the RAW of a JPEG. An X-T50 keeps it when the JPEG goes. For each
    /// combination, a camera has to show once that it does so too.
    func partners(of urls: [URL]) -> [Partner] {
        func stem(_ place: String) -> String { (place as NSString).deletingPathExtension.lowercased() }
        func format(_ place: String) -> String { (place as NSString).pathExtension.lowercased() }
        let going = Set(urls.map { String($0.standardizedFileURL.path.dropFirst(prefix.count)) })
        return condition.withLock {
            files.filter { !going.contains($0.key) }.compactMap { place, stored in
                let others = going.filter { other in
                    stem(other) == stem(place) || files[other]?.file.companions.contains {
                        ((other as NSString).deletingLastPathComponent as NSString).appendingPathComponent($0) == place
                    } == true
                }
                guard !others.allSatisfy({ staying.contains(format($0) + ">" + format(place)) }) else { return nil }
                // A protected file stays anyway, and shows nothing about the next one.
                let sameCard = others.filter { !stored.file.isLocked && files[$0]?.file.storage == stored.file.storage }
                return Partner(url: url.appendingPathComponent(place), shows: Set(sameCard.map { format($0) + ">" + format(place) }))
            }
        }
    }

    /// After the others were deleted and all of these were still there.
    func trust(_ partners: [Partner]) { condition.withLock { for partner in partners { staying.formUnion(partner.shows) } } }

    /// Asks the camera itself, not what was read before. One that reads no parts is only asked if `downloading`.
    func begins(_ url: URL, with head: Data, downloading: Bool = false) throws -> Bool {
        guard let file = stored(url)?.file else { throw CameraError.incomplete }
        let readsParts = condition.withLock { readsParts }
        return try asking { try queue.sync {
            if readsParts {
                let data = try file.read(at: 0, count: head.count)
                return !data.isEmpty && head.starts(with: data)
            }
            guard downloading else { return true }
            let again = store.appendingPathComponent(UUID().uuidString)
            defer { unlink(again.path) }
            try file.download(to: again)
            return try Self.head(of: again) == head
        } }
    }

    /// `begins` can't check a camera that reads no parts, so its copy comes from the camera and not from here.
    func forgetWhole(_ url: URL) {
        guard let stored = stored(url) else { return }
        condition.withLock {
            guard !readsParts, stored.missing == 0 else { return }
            storedBytes -= Int64(stored.blocks.count) * Self.block
            stored.blocks = Array(repeating: false, count: stored.blocks.count)
            stored.missing = stored.blocks.count
            stored.ready = nil
            unlink(stored.url.path)
        }
    }

    static func head(of copy: URL) throws -> Data {
        let handle = try FileHandle(forReadingFrom: copy)
        defer { try? handle.close() }
        return try handle.read(upToCount: 64 << 10) ?? Data()
    }

    func hasCompanions(_ urls: [URL]) -> Bool { urls.contains { stored($0)?.file.companions.isEmpty == false } }

    /// Deletes files on the camera for good, each RAW before the JPEG it belongs to. What is deleted
    /// before an error leaves the folder.
    func delete(_ urls: [URL]) throws {
        try requireDeletable(urls)
        let files = urls.compactMap { url in stored(url).map { (url: url, stored: $0) } }
        try asking { try queue.sync {
            for (url, stored) in files.sorted(by: { $0.stored.file.companions.count < $1.stored.file.companions.count }) {
                try stored.file.delete()
                condition.withLock {
                    self.files = self.files.filter { $0.value !== stored }
                    deleted.insert(stored.url)
                    storedBytes -= Int64(stored.blocks.count - stored.missing) * Self.block
                }
                unlink(stored.url.path)
                unlink(url.path)
            }
        } }
    }

    private func stored(_ url: URL) -> Stored? {
        let path = url.standardizedFileURL.path
        guard path.hasPrefix(prefix) else { return nil }
        let place = String(path.dropFirst(prefix.count))
        return condition.withLock { files[place] }
    }

    private func bytes(_ range: Range<Int64>, of stored: Stored, isCancelled: () -> Bool) throws -> Data {
        try fetch(range, of: stored, priority: Self.priority, isCancelled: isCancelled)
        return try read(range, of: stored)
    }

    private func read(_ range: Range<Int64>, of stored: Stored) throws -> Data {
        guard !range.isEmpty else { return Data() }
        let descriptor = open(stored.url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw Self.posixError }
        defer { Darwin.close(descriptor) }
        var data = Data(count: range.count)
        let count = data.withUnsafeMutableBytes { pread(descriptor, $0.baseAddress, $0.count, range.lowerBound) }
        guard count == range.count else { throw CameraError.incomplete }
        return data
    }

    /// The photo on screen is asked for at a higher quality of service than its neighbors.
    private static var priority: Int { Int(qos_class_self().rawValue) }

    private func fetch(_ range: Range<Int64>, of stored: Stored, priority: Int, isCancelled: () -> Bool) throws {
        guard !range.isEmpty else { return }
        assert(!Thread.isMainThread, "the camera must not hold up the app")
        condition.lock()
        defer { condition.unlock() }
        stored.lastUse = .now
        let blocks = Int(range.lowerBound / Self.block)..<Int((range.upperBound - 1) / Self.block) + 1
        order += 1
        let request = Request(stored, blocks: blocks, priority: priority, order: order)
        guard request.next != nil else { return }
        if isClosed { throw CancellationError() }
        guard isConnected else { throw CameraError.disconnected }
        requests.append(request)
        defer { requests.removeAll { $0 === request } }
        if !isReading {
            isReading = true
            queue.async { [self] in work() }
        }
        while request.next != nil {
            if let failure = request.failure { throw failure }
            if isCancelled() { throw CancellationError() }
            condition.wait(until: Date(timeIntervalSinceNow: 0.1))
        }
    }

    // MARK: Talking to the camera

    /// One request at a time: the most urgent, and among equals the latest, which is what is on screen.
    private func work() {
        while true {
            condition.lock()
            guard !isClosed, let request = requests.filter({ $0.failure == nil && $0.next != nil })
                .max(by: { ($0.priority, $0.order) < ($1.priority, $1.order) }), let first = request.next else {
                isReading = false
                condition.unlock()
                return
            }
            let stored = request.stored, file = stored.file
            var last = first
            while last + 1 < request.blocks.upperBound, !stored.blocks[last + 1], Int64(last + 2 - first) * Self.block <= Self.chunk { last += 1 }
            let takesWhole = !readsParts
            makeRoom(for: stored)
            condition.unlock()
            do {
                if takesWhole {
                    try download(stored, file)
                } else {
                    let range = Int64(first) * Self.block..<min(Int64(last + 1) * Self.block, file.size)
                    do {
                        try readPart(range, of: stored, file)
                    } catch let error as CameraError where error != .disconnected && error != .noAnswer {
                        // Reading a part is optional for a camera, and some only do it for the first 4 GB.
                        do { try download(stored, file) } catch let other { throw other as? CameraError == .disconnected ? other : error }
                        condition.withLock { if case .refused = error, !hasReadPart { readsParts = false } }
                    }
                }
            } catch {
                let lost = Self.lost(error)
                condition.withLock {
                    // Everything waits for the same camera.
                    if lost != nil { isConnected = false }
                    fail(isConnected ? requests.filter { $0.stored === stored } : requests, error)
                }
                if let lost { failed?(lost) }
            }
        }
    }

    private static func lost(_ error: any Error) -> CameraError? {
        guard let error = error as? CameraError, error == .disconnected || error == .noAnswer else { return nil }
        return error
    }

    /// For requests of Clean Up, which don't wait in line with the readers.
    private func asking<Answer>(_ request: () throws -> Answer) throws -> Answer {
        do { return try request() } catch {
            if let lost = Self.lost(error) {
                condition.withLock { isConnected = false }
                failed?(lost)
            }
            throw error
        }
    }

    private func fail(_ requests: [Request], _ error: any Error) {
        for request in requests where request.failure == nil { request.failure = error }
        condition.broadcast()
    }

    private func readPart(_ range: Range<Int64>, of stored: Stored, _ file: any CameraFile) throws {
        if Self.isLong(file.size), range.upperBound > 1 << 32 { try requireTruth(file) }
        let descriptor = open(stored.url.path, O_WRONLY | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw Self.posixError }
        defer { Darwin.close(descriptor) }
        guard ftruncate(descriptor, file.size) == 0 else { throw Self.posixError }
        var offset = range.lowerBound
        while offset < range.upperBound {
            let data = try file.read(at: offset, count: Int(range.upperBound - offset))
            guard !data.isEmpty, Int64(data.count) <= range.upperBound - offset else { throw CameraError.incomplete }
            try Self.write(data, to: descriptor, at: offset)
            offset += Int64(data.count)
        }
        condition.withLock {
            hasReadPart = true
            for index in Int(range.lowerBound / Self.block)..<Int((range.upperBound - 1) / Self.block) + 1 where !stored.blocks[index] {
                stored.blocks[index] = true
                stored.missing -= 1
            }
            storedBytes += Int64(range.count)
            condition.broadcast()
        }
    }

    private func download(_ stored: Stored, _ file: any CameraFile) throws {
        let arriving = store.appendingPathComponent(UUID().uuidString)
        defer { unlink(arriving.path) }
        try file.download(to: arriving)
        var status = stat()
        guard lstat(arriving.path, &status) == 0, status.st_mode & S_IFMT == S_IFREG, status.st_size == file.size,
              rename(arriving.path, stored.url.path) == 0 else { throw CameraError.incomplete }
        condition.withLock {
            storedBytes += Int64(stored.missing) * Self.block
            stored.blocks = Array(repeating: true, count: stored.blocks.count)
            stored.missing = 0
            condition.broadcast()
        }
    }

    static func isLong(_ size: Int64) -> Bool { size > 1 << 32 }

    /// A camera that counts in 32 bits starts over at 4 GB and would fill the rest with the wrong part.
    private func requireTruth(_ file: any CameraFile) throws {
        let count = Int(min(1 << 16, file.size - (1 << 32)))
        let start = try file.read(at: 0, count: count), beyond: Data
        // Some never answer there, and are fine otherwise.
        do { beyond = try file.read(at: 1 << 32, count: count) } catch CameraError.noAnswer { throw CameraError.incomplete }
        let shared = min(start.count, beyond.count)
        guard shared > 0, start.prefix(shared) != beyond.prefix(shared) else { throw CameraError.incomplete }
    }

    /// Lets go of what was looked at longest ago. A file in use a moment ago may be about to be opened.
    private func makeRoom(for stored: Stored) {
        guard storedBytes > capacity else { return }
        let waiting = Set(requests.map { ObjectIdentifier($0.stored) } + [ObjectIdentifier(stored)])
        let old = files.values.filter { $0.missing < $0.blocks.count && !waiting.contains(ObjectIdentifier($0)) && $0.lastUse.duration(to: .now) > .seconds(60) }
        for other in old.sorted(by: { $0.lastUse < $1.lastUse }) where storedBytes > capacity * 3 / 4 {
            unlink(other.url.path)
            storedBytes -= Int64(other.blocks.count - other.missing) * Self.block
            other.blocks = Array(repeating: false, count: other.blocks.count)
            other.missing = other.blocks.count
            other.ready = nil
        }
    }

    /// Unlike `FileHandle`, tells a full disk from other failures.
    static func write(_ data: Data, to descriptor: Int32, at offset: Int64) throws {
        try data.withUnsafeBytes { bytes in
            var written = 0
            while written < bytes.count {
                let count = pwrite(descriptor, bytes.baseAddress! + written, bytes.count - written, offset + Int64(written))
                if count > 0 { written += count } else if errno != EINTR { throw posixError }
            }
        }
    }

    private static var posixError: POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }

    #if LOUPPE_TEST_SEAMS
    var waitingForTesting: Int { condition.withLock { requests.count } }
    var filesForTesting: [String: any CameraFile] { condition.withLock { files.mapValues(\.file) } }
    func ageForTesting() { condition.withLock { for stored in files.values { stored.lastUse = .now - .seconds(120) } } }
    #endif
}
