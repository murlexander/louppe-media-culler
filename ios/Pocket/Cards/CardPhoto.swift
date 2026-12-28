import Foundation

/// One shot on a card: a RAW, a JPEG or HEIF, both of them, or a video.
struct CardPhoto: Hashable, Sendable {
    var photo: Photo
    var raw: CardFile?
    /// The JPEG or HEIF.
    var still: CardFile?
    var video: CardFile?
    /// The card did not give out the start of the file, so this is not the name the shot has otherwise.
    /// It is not imported: next time it could not be recognised, and would arrive twice.
    var isUnread = false
    /// The file itself says when it was taken.
    var hasOwnDate = false

    /// What Photos has to be told about the moment. A video says it itself, and with its time zone.
    var dateToSet: Date? { photo.date == .distantPast || (video != nil && hasOwnDate) ? nil : photo.date }

    var id: String { photo.id }
    /// The photo with the types of its files, for the filter. The second file of a pair may come late.
    var listed: Photo {
        var photo = photo
        photo.files = FileKind(hasRaw: raw != nil, still: still.map { FileKind.name(ofType: $0.type) }, video: video.map { FileKind.name(ofType: $0.type) })
        return photo
    }
    var isPair: Bool { raw != nil && still != nil }
    /// The cheapest file to show it from. The JPEG inside a RAW is smaller than the one beside it.
    var shown: CardFile { raw ?? still ?? video! }
    /// The file with the most detail that needs no developing.
    var sharpest: CardFile { still ?? raw ?? video! }

    /// What goes into Photos. A shot with one file is imported as it is, whatever is chosen for pairs.
    func files(_ parts: ImportParts) -> [CardFile] {
        if let raw, let still {
            return switch parts {
            case .both: [still, raw]
            case .jpeg: [still]
            case .raw: [raw]
            }
        }
        return [raw, still, video].compactMap(\.self)
    }

    static let prefix = "card:"
    static func isOnCard(_ id: String) -> Bool { id.hasPrefix(prefix) }
}

/// The names of the files of a shot. RAW and JPEG can be seen as one photo, which has the name of the
/// shot, or each as a photo of its own, which adds the kind of the file to it.
extension CardPhoto {
    static func file(_ kind: CardFile.Kind, of shot: String) -> String { shot + "#" + kind.rawValue }

    /// The kind of the one file that this is the name of. Nil for a whole shot, a video, or a photo in the library.
    /// Asked several times for every photo at every mark, so the last letter rules most of them out first.
    static func kind(of id: String) -> CardFile.Kind? {
        switch id.utf8.last {
        case UInt8(ascii: "w"): id.hasSuffix("#raw") ? .raw : nil
        case UInt8(ascii: "l"): id.hasSuffix("#still") ? .still : nil
        default: nil
        }
    }

    /// The shot that a file belongs to, or the photo itself.
    static func shot(of id: String) -> String { kind(of: id).map { String(id.dropLast($0.rawValue.count + 1)) } ?? id }

    /// The kinds that a shot has files of.
    var kinds: Set<CardFile.Kind> { Set([raw, still, video].compactMap { $0?.kind }) }

    /// This shot as if it had only that file, under its own name.
    func only(_ kind: CardFile.Kind) -> CardPhoto {
        var one = self
        if kind == .raw { one.still = nil } else { one.raw = nil }
        return one
    }

    /// The same with the name of the file, which is what the grid and the viewer show.
    func alone(_ kind: CardFile.Kind) -> CardPhoto {
        var one = only(kind)
        one.photo.id = Self.file(kind, of: id)
        return one
    }

    /// What a file of this shot is called: RAW, JPEG, HEIF.
    func fileName(_ kind: CardFile.Kind) -> String { kind == .raw ? "RAW" : listed.files?.still ?? "JPEG" }

    /// Each file as a photo of its own, the JPEG first. A video stays what it is.
    var separate: [CardPhoto] { video != nil ? [self] : [still, raw].compactMap { $0.map { alone($0.kind) } } }
}

extension Photo {
    /// The whole shot that a file belongs to, with the same facts, or the photo itself.
    var shot: Photo {
        guard CardPhoto.kind(of: id) != nil else { return self }
        var shot = self
        shot.id = CardPhoto.shot(of: id)
        return shot
    }
}

/// What to import of a shot that is there twice.
enum ImportParts: String, CaseIterable, Codable, Sendable { case both, jpeg, raw }

/// Puts files together into shots while a card is still being listed. A partner may come late.
struct CardAssembler {
    fileprivate struct Place: Hashable { var folder: String, base: String, isVideo: Bool, number: Int }
    private struct Open { var raw: CardFile?, still: CardFile?, video: CardFile?; var id: String? }
    private struct Name: Hashable { let base: String, isVideo: Bool }
    /// `head` is also nil when the file was read in vain.
    private struct Unnamed { let new: New; var isRead = false, head: PictureFile.Head? }

    private var places: [Place: Open] = [:]
    private var known: Set<String> = []
    private var ids: Set<String> = []
    /// In the order of the list.
    private var unnamed: [Name: [Unnamed]] = [:]

    /// A file that starts a new shot, and has to be looked into before the shot has a name.
    struct New: Sendable { fileprivate let place: Place; let file: CardFile }
    enum Placed { case new(New), partner(id: String?), twice }
    /// A shot that has its name, and the start of the file it was named by.
    struct Named { let shot: CardPhoto, file: CardFile, head: PictureFile.Head? }

    mutating func place(_ file: CardFile) -> Placed {
        guard known.insert(file.path).inserted else { return .twice }
        var place = Place(folder: file.folder, base: file.base, isVideo: file.kind == .video, number: 0)
        while var open = places[place] {
            switch file.kind {
            case .raw where open.raw == nil: open.raw = file
            case .still where open.still == nil: open.still = file
            // A third file of that name, such as a HEIF beside a RAW and its JPEG, stands alone.
            default: place.number += 1; continue
            }
            places[place] = open
            return .partner(id: open.id)
        }
        places[place] = Open(raw: file.kind == .raw ? file : nil, still: file.kind == .still ? file : nil, video: file.kind == .video ? file : nil)
        let new = New(place: place, file: file)
        unnamed[Name(base: file.base, isVideo: file.kind == .video), default: []].append(Unnamed(new: new))
        return .new(new)
    }

    /// Takes the start of a file, or nil if it can’t be read, and answers with the shots that have their
    /// names now. Of two copies the one listed first gets the plain name, whichever is read first: marks
    /// are kept by name. So one that was read waits while a file before it may turn out to be the same
    /// shot, and those files are named too.
    mutating func finish(_ new: New, _ head: PictureFile.Head?) -> (named: [Named], awaited: [CardFile]) {
        let name = Name(base: new.file.base, isVideo: new.file.kind == .video)
        var named: [Named] = [], left: [Unnamed] = [], awaited: [CardFile] = []
        for var one in unnamed[name] ?? [] {
            if one.new.place == new.place { (one.isRead, one.head) = (true, head) }
            let before = one.isRead ? left.filter { Self.mayBeSame($0, one) } : []
            if one.isRead, before.isEmpty { named.append(self.name(one)) } else { left.append(one) }
            awaited += before.filter { !$0.isRead }.map(\.new.file)
        }
        unnamed[name] = left.isEmpty ? nil : left
        return (named, awaited)
    }

    private static func mayBeSame(_ earlier: Unnamed, _ one: Unnamed) -> Bool {
        guard !earlier.isRead, one.head?.stamp != nil else { return id(earlier) == id(one) }
        guard let taken = one.head?.date, let written = earlier.new.file.modified else { return true }
        // No file is older than its shot. Two days are more than time zones can make of that.
        return written > taken.addingTimeInterval(-2 * 86400)
    }

    /// The name of a shot is the file’s name with the moment on the camera’s clock: the same in any
    /// reader and time zone, whether or not the partner is still there, and different on two cards
    /// that both hold a DSCF0001.
    private static func id(_ one: Unnamed) -> String {
        let file = one.new.file
        var id = CardPhoto.prefix + file.base
        if let stamp = one.head?.stamp { id += ":" + stamp } else {
            // The file’s own time is written in local time, so only what no time zone changes is used.
            let time = file.modified.map { Int($0.timeIntervalSince1970) % 900 / 2 } ?? 0
            id += ":" + "\(file.folder.split(separator: "/").last ?? "")/\(file.size)/\(time)"
        }
        return file.kind == .video ? id + ":video" : id
    }

    private mutating func name(_ one: Unnamed) -> Named {
        let file = one.new.file, head = one.head ?? PictureFile.Head()
        var id = Self.id(one)
        // The same shot once more on this card: a copy in another folder, or a third file.
        if !ids.insert(id).inserted {
            id += ":" + "\(file.folder.split(separator: "/").last ?? "")/\(file.name)"
            ids.insert(id)
        }
        var open = places[one.new.place]!
        open.id = id
        places[one.new.place] = open
        var photo = Photo(id: id, date: head.date ?? file.modified ?? .distantPast, coordinate: head.coordinate, zone: head.zone)
        if head.width > 0, head.height > 0 { (photo.width, photo.height) = (head.width, head.height) }
        photo.isVideo = file.kind == .video
        photo.duration = head.duration
        let shot = CardPhoto(photo: photo, raw: open.raw, still: open.still, video: open.video, isUnread: one.head == nil, hasOwnDate: head.stamp != nil)
        return Named(shot: shot, file: file, head: one.head)
    }

    /// The files of a shot that has its name, after a partner came.
    func files(of file: CardFile) -> (raw: CardFile?, still: CardFile?)? {
        var place = Place(folder: file.folder, base: file.base, isVideo: false, number: 0)
        while let open = places[place] {
            if open.raw == file || open.still == file { return (open.raw, open.still) }
            place.number += 1
        }
        return nil
    }
}
