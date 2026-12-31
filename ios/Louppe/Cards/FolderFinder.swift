#if DEBUG
import Foundation
import os

/// For tests: a folder that comes and goes as a card would on the USB port, since simulators have
/// none. It is not part of the app that is installed.
///
/// `POCKET_CARD` is the folder. `POCKET_CARD_SLOW` holds back every read by so many milliseconds, and
/// every copy by four times that. `POCKET_CARD_SLOW_COPY` holds back the copies alone. `POCKET_CARD_CUT`
/// breaks its first list off after so many files. With `POCKET_FORGET`, no photo is found in the library again.
@MainActor final class FolderFinder: CardFinder {
    private let folder: URL
    private let environment = ProcessInfo.processInfo.environment
    private weak var center: CardCenter?
    private var card: LoggedCard?

    init?() {
        guard let path = ProcessInfo.processInfo.environment["POCKET_CARD"] else { return nil }
        folder = URL(fileURLWithPath: path)
    }

    func start(center: CardCenter) {
        self.center = center
        center.accessChanged(.allowed)
        Task {
            while true {
                look()
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
    }

    private func look() {
        let isThere = FileManager.default.fileExists(atPath: folder.path)
        if let gone = card, !isThere {
            card = nil
            center?.disconnect(gone)
        } else if card == nil, isThere {
            let delay = Int(environment["POCKET_CARD_SLOW"] ?? "") ?? 0
            let copyDelay = Int(environment["POCKET_CARD_SLOW_COPY"] ?? "") ?? delay * 4
            let new = LoggedCard(SlowCard(FolderCard(folder, isFolder: false), delay: delay, copyDelay: copyDelay, cut: Int(environment["POCKET_CARD_CUT"] ?? "")))
            card = new
            center?.connect(new, needsAccess: true)
        }
    }

    func askForAccess() async { center?.accessChanged(.allowed) }

    func cameBack() {}
}

/// As if the library held none of the photos imported before.
struct ForgetfulStore: PhotoStore {
    func add(_ files: [ImportedFile], date: Date?, place: PlaceGuess.Place?, note: @escaping @Sendable (String) throws -> Void) async throws -> String { throw CocoaError(.featureUnsupported) }
    func present(_ ids: [String]) async -> Set<String> { [] }
}

private final class SlowCard: Card {
    private let inner: FolderCard, delay: Int, copyDelay: Int, cut: OSAllocatedUnfairLock<Int?>
    init(_ inner: FolderCard, delay: Int, copyDelay: Int, cut: Int?) { (self.inner, self.delay, self.copyDelay, self.cut) = (inner, delay, copyDelay, OSAllocatedUnfairLock(initialState: cut)) }

    var name: String { inner.name }
    var isCamera: Bool { inner.isCamera }
    var isPresent: Bool { inner.isPresent }
    var isFolder: Bool { inner.isFolder }
    var foreign: [String: Int] { inner.foreign }
    func close() { inner.close() }

    func list() -> AsyncThrowingStream<[CardFile], any Error> {
        guard let count = cut.withLock({ defer { $0 = nil }; return $0 }) else { return inner.list() }
        let all = inner.list()
        return AsyncThrowingStream { stream in
            Task {
                do {
                    for try await files in all where !files.isEmpty { stream.yield(Array(files.prefix(count))); break }
                    stream.finish(throwing: CardError.closed("It closed the connection. Try again, or unplug it and plug it in again."))
                } catch { stream.finish(throwing: error) }
            }
        }
    }
    func read(_ file: CardFile, at offset: Int64, count: Int) async throws -> Data {
        try await Task.sleep(for: .milliseconds(delay))
        return try await inner.read(file, at: offset, count: count)
    }
    func copy(_ file: CardFile, to place: URL, progress: @escaping @Sendable (Int64) -> Void) async throws {
        try await Task.sleep(for: .milliseconds(copyDelay))
        try await inner.copy(file, to: place, progress: progress)
    }
    func address(of file: CardFile) async throws -> URL? { try await inner.address(of: file) }
    func thumbnail(of file: CardFile, side: Int) async throws -> Data? { try await inner.thumbnail(of: file, side: side) }
}
#endif
