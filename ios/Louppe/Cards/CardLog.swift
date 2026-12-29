import Foundation

/// What happened with cards and cameras, for the first tries on a real phone. It lies in the app’s
/// Documents folder and holds names of devices, counts, speeds and errors, never pictures or places.
final class CardLog: @unchecked Sendable {
    static let shared = CardLog(url: URL.documentsDirectory.appending(path: "card-log.txt"))

    private let url: URL
    private let queue = DispatchQueue(label: "card log", qos: .utility)
    private static let limit = 512 << 10

    init(url: URL) { self.url = url }

    func write(_ text: String) {
        let time = Date()
        queue.async { [url] in
            let line = Data("\(time.formatted(.iso8601.time(includingFractionalSeconds: true))) \(text)\n".utf8)
            if let size = try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int, size > Self.limit {
                // The older half goes.
                if let all = try? Data(contentsOf: url) { try? all.suffix(Self.limit / 2).write(to: url) }
            }
            if let handle = try? FileHandle(forWritingTo: url) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: line)
            } else {
                try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? line.write(to: url)
            }
        }
    }

    /// Waits until everything so far is in the file.
    func flush() { queue.sync {} }

    static func seconds(_ time: Duration) -> String { String(format: "%.2f s", time / .seconds(1)) }

    static func describe(_ error: any Error) -> String {
        let error = error as NSError
        return "\(error.domain) \(error.code) \(error.localizedDescription)"
    }
}

/// Notes speeds and the first failures of any card.
final class LoggedCard: Card, @unchecked Sendable {
    private struct Sum { var reads = 0, bytes: Int64 = 0, time = Duration.zero, failures = 0 }

    let inner: any Card
    private let log: CardLog
    private let lock = NSLock()
    private var sum = Sum()

    init(_ inner: any Card, log: CardLog = .shared) { (self.inner, self.log) = (inner, log) }

    var name: String { inner.name }
    var isCamera: Bool { inner.isCamera }
    var isPresent: Bool { inner.isPresent }
    var isFolder: Bool { inner.isFolder }
    var maker: Int { inner.maker }
    var foreign: [String: Int] { inner.foreign }

    private func failed(_ what: String, _ file: CardFile, _ error: any Error) {
        guard !(error is CancellationError) else { return }
        let count = lock.withLock { sum.failures += 1; return sum.failures }
        if count <= 20 { log.write("\(what) failed for .\(file.type), \(file.size) bytes: \(CardLog.describe(error))") }
    }

    func list() -> AsyncThrowingStream<[CardFile], any Error> {
        AsyncThrowingStream { continuation in
            let work = Task {
                let start = ContinuousClock.now
                var counts: [String: Int] = [:]
                // Which way the files run from one to the next, by date, or by name where the camera gives no dates.
                // It says nothing of the dates and names themselves.
                var pieces = 0, up = 0, down = 0, undated = 0, last: CardFile.Age?
                func sayOrder() { log.write("piece \(pieces) after \(CardLog.seconds(start.duration(to: .now))), \(counts.values.reduce(0, +)) files so far, \(undated) without a date, going to a newer one \(up) times and to an older one \(down) times") }
                func say(_ how: String) {
                    log.write("list \(how) after \(start.duration(to: .now).formatted(.units(allowed: [.seconds], fractionalPart: .show(length: 2)))): " + (counts.isEmpty ? "nothing" : counts.sorted { $0.key < $1.key }.map { "\($0.value) .\($0.key)" }.joined(separator: ", ")))
                }
                do {
                    for try await files in inner.list() {
                        if counts.isEmpty { log.write("first files after \(start.duration(to: .now))") }
                        for file in files {
                            counts[file.type, default: 0] += 1
                            if file.modified == nil { undated += 1 }
                            if let last { if file.age > last { up += 1 } else { down += 1 } }
                            last = file.age
                        }
                        pieces += 1
                        if pieces <= 3 { sayOrder() }
                        continuation.yield(files)
                    }
                    if pieces > 3 { sayOrder() }
                    say("done")
                    if !inner.foreign.isEmpty { log.write("left aside: \(inner.foreign)") }
                    continuation.finish()
                } catch {
                    say("ended by \(CardLog.describe(error))")
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in work.cancel() }
        }
    }

    func read(_ file: CardFile, at offset: Int64, count: Int) async throws -> Data {
        let start = ContinuousClock.now
        do {
            let data = try await inner.read(file, at: offset, count: count)
            if data.count != count { log.write("read gave \(data.count) of \(count) bytes at \(offset) of .\(file.type)") }
            let time = start.duration(to: .now)
            let now = lock.withLock { sum.reads += 1; sum.bytes += Int64(data.count); sum.time += time; return sum }
            if now.reads <= 5 { log.write("read \(data.count) bytes of .\(file.type) in \(time)") }
            if now.reads % 200 == 0 { log.write("\(now.reads) reads, \(now.bytes) bytes, \(Self.speed(now.bytes, now.time))") }
            return data
        } catch { failed("read at \(offset)", file, error); throw error }
    }

    func copy(_ file: CardFile, to place: URL, progress: @escaping @Sendable (Int64) -> Void) async throws {
        let start = ContinuousClock.now
        do {
            try await inner.copy(file, to: place, progress: progress)
            log.write("copied .\(file.type), \(file.size) bytes, \(Self.speed(file.size, start.duration(to: .now)))")
        } catch { failed("copy", file, error); throw error }
    }

    func address(of file: CardFile) async throws -> URL? { try await inner.address(of: file) }

    func thumbnail(of file: CardFile, side: Int) async throws -> Data? {
        do { return try await inner.thumbnail(of: file, side: side) } catch { failed("thumbnail", file, error); throw error }
    }

    func close() { inner.close() }
    func onLost(_ tell: @escaping @Sendable (String?) -> Void) { inner.onLost(tell) }

    private static func speed(_ bytes: Int64, _ time: Duration) -> String { String(format: "%.1f MB/s", Double(bytes) / 1e6 / max(0.001, time / .seconds(1))) }
}
