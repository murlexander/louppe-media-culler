import Foundation

/// One file on a card or camera, as its listing describes it.
struct CardFile: Hashable, Sendable {
    enum Kind: String, Codable, Sendable { case raw, still, video }

    /// Folders and name, the same for as long as the card is connected.
    let path: String
    let size: Int64
    /// Nil also for a date that can’t be true. For the files of an X-T50 on a cable iOS gives one billions
    /// of years ahead, too large for the calendar and for an Int.
    let modified: Date?
    /// Known from its type. Asked for every pick at each mark, so it is not looked up anew.
    let kind: Kind

    var name: String { String(path[(path.lastIndex(of: "/").map { path.index(after: $0) } ?? path.startIndex)...]) }
    var folder: String { path.lastIndex(of: "/").map { String(path[..<$0]) } ?? "" }
    var type: String { Self.type(name) }
    private static func type(_ name: String) -> String { name.lastIndex(of: ".").map { name[name.index(after: $0)...].lowercased() } ?? "" }
    var base: String { (name.lastIndex(of: ".").map { String(name[..<$0]) } ?? name).uppercased() }

    /// Where it stands by time. Of files with the same date the later name counts as newer, and one
    /// without a date as older than any other.
    struct Age: Comparable, Sendable {
        var date: Date
        let path: String
        static func < (a: Age, b: Age) -> Bool { a.date == b.date ? a.path < b.path : a.date < b.date }
    }
    var age: Age { Age(date: modified ?? .distantPast, path: path) }

    static let raws: Set = ["raf", "dng", "cr2", "cr3", "crw", "nef", "nrw", "arw", "sr2", "srf", "orf", "rw2", "raw", "pef", "srw", "3fr", "fff", "iiq", "rwl", "gpr", "erf", "mrw", "x3f", "dcr", "mos", "ori"]
    static let stills: Set = ["jpg", "jpeg", "hif", "heif", "heic", "png", "tif", "tiff", "jxl"]
    static let videos: Set = ["mov", "mp4", "m4v"]
    private static let kinds: [String: Kind] = Dictionary(uniqueKeysWithValues: raws.map { ($0, .raw) } + stills.map { ($0, .still) } + videos.map { ($0, .video) })

    /// Shots that only the maker's own programs open, and that Photos turns down.
    private static let foreign: Set = ["crm", "r3d", "nev", "braw", "mxf", "mts", "m2ts", "avi", "insv", "insp", "360", "osv", "arq"]
    /// Small copies that Sony cameras keep of their videos.
    private static let copies = ["/M4ROOT/SUB/", "/M4ROOT/THMBNL/"]

    /// From 1970 to 2100.
    private static let years = Date(timeIntervalSince1970: 0)..<Date(timeIntervalSince1970: 4_102_444_800)

    /// Nil for anything that is no picture or video, and for the hidden twins a Mac leaves on cards.
    init?(path: String, size: Int64, modified: Date?) {
        guard let kind = Self.kinds[Self.type(path)] else { return nil }
        (self.path, self.size, self.modified, self.kind) = (path, size, modified.flatMap { Self.years.contains($0) ? $0 : nil }, kind)
        guard size > 0, !name.hasPrefix("."), !Self.isCopy(path) else { return nil }
    }

    private static func isCopy(_ path: String) -> Bool { let path = "/" + path.uppercased(); return copies.contains { path.contains($0) } }

    /// The type of a shot that has to stay on the card. Nil for everything else.
    static func foreignType(_ path: String) -> String? {
        let name = (path as NSString).lastPathComponent, type = (name as NSString).pathExtension.lowercased()
        return foreign.contains(type) && !name.hasPrefix(".") && !isCopy(path) ? type.uppercased() : nil
    }

    /// Whether a copy of this many bytes is the whole file. A camera on a cable can’t say how large a file
    /// of more than 4 GB is, and gives the largest number it has.
    func isWhole(_ bytes: Int64) -> Bool { size == Int64(UInt32.max) ? bytes > size : bytes == size }
}

enum CardError: LocalizedError, Equatable {
    case disconnected
    /// The file is there but its bytes could not be read.
    case unreadable(String)
    /// Fewer bytes arrived than the file holds.
    case incomplete(String)
    /// The card or camera cannot be opened at all, and why.
    case closed(String)
    /// The list is complete except for one place, and why. No pair is torn by it.
    case partly(String)

    var errorDescription: String? {
        switch self {
        case .disconnected: "It was disconnected."
        case .unreadable(let name): "\(name) can’t be read."
        case .incomplete(let name): "Only part of \(name) could be read."
        case .closed(let why), .partly(let why): why
        }
    }
}

/// A connected card or camera. It can only be read: nothing here writes to it, and nothing may.
protocol Card: AnyObject, Sendable {
    var name: String { get }
    /// A camera answers one request at a time.
    var isCamera: Bool { get }
    /// Chosen by hand in the document picker.
    var isFolder: Bool { get }
    /// The number of its maker on USB, or 0.
    var maker: Int { get }
    /// Shots the last list met that have to stay on the card, counted by type.
    var foreign: [String: Int] { get }
    /// Whether it still answers. Drives chosen as folders go without a word.
    var isPresent: Bool { get }

    /// Its pictures and videos, in portions as they are found. A camera may name files twice.
    func list() -> AsyncThrowingStream<[CardFile], any Error>

    /// Exactly these bytes, or an error.
    func read(_ file: CardFile, at offset: Int64, count: Int) async throws -> Data

    /// Writes the whole file to a new place on this device and reports the bytes written so far.
    func copy(_ file: CardFile, to place: URL, progress: @escaping @Sendable (Int64) -> Void) async throws

    /// Where the file can be played from, or nil when the camera hands out no address. Call
    /// `stopAccessingSecurityScopedResource` when done.
    func address(of file: CardFile) async throws -> URL?

    /// The card's own small picture of a file, for files that hold none Louppe can read by itself.
    func thumbnail(of file: CardFile, side: Int) async throws -> Data?

    /// Lets go of the card. It stays as it is.
    func close()

    /// Told, on any thread, when a card that was listed gives nothing out any more, and why. Told nil
    /// when it does again.
    func onLost(_ tell: @escaping @Sendable (String?) -> Void)
}

extension Card {
    var maker: Int { 0 }
    var foreign: [String: Int] { [:] }
    func onLost(_ tell: @escaping @Sendable (String?) -> Void) {}
}
