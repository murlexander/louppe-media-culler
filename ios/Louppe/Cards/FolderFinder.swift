#if DEBUG
import Foundation

/// For tests: a folder that comes and goes as a card would on the USB port, since simulators have
/// none. It is not part of the app that is installed.
///
/// `POCKET_CARD` is the folder. `POCKET_CARD_SLOW_COPY` holds back every copy by so many milliseconds.
/// With `POCKET_FORGET`, no photo is found in the library again.
@MainActor final class FolderFinder: CardFinder {
    private let folder: URL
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
            let delay = Int(ProcessInfo.processInfo.environment["POCKET_CARD_SLOW_COPY"] ?? "") ?? 0
            let new = LoggedCard(SlowCard(FolderCard(folder, isFolder: false), delay: delay))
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
    private let inner: FolderCard, delay: Int
    init(_ inner: FolderCard, delay: Int) { (self.inner, self.delay) = (inner, delay) }

    var name: String { inner.name }
    var isCamera: Bool { inner.isCamera }
    var isPresent: Bool { inner.isPresent }
    var isFolder: Bool { inner.isFolder }
    var foreign: [String: Int] { inner.foreign }
    func close() { inner.close() }

    func list() -> AsyncThrowingStream<[CardFile], any Error> { inner.list() }
    func read(_ file: CardFile, at offset: Int64, count: Int) async throws -> Data { try await inner.read(file, at: offset, count: count) }
    func copy(_ file: CardFile, to place: URL, progress: @escaping @Sendable (Int64) -> Void) async throws {
        try await Task.sleep(for: .milliseconds(delay))
        try await inner.copy(file, to: place, progress: progress)
    }
    func address(of file: CardFile) async throws -> URL? { try await inner.address(of: file) }
    func thumbnail(of file: CardFile, side: Int) async throws -> Data? { try await inner.thumbnail(of: file, side: side) }
}
#endif
