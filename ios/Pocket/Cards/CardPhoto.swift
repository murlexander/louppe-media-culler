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

/// What to import of a shot that is there twice.
enum ImportParts: String, CaseIterable, Codable, Sendable { case both, jpeg, raw }

/// Puts files together into shots while a card is still being listed. A partner may come late.
struct CardAssembler {
    fileprivate struct Place: Hashable { var folder: String, base: String, isVideo: Bool, number: Int }
    private struct Open { var raw: CardFile?, still: CardFile?, video: CardFile?; var id: String? }

    private var places: [Place: Open] = [:]
    private var known: Set<String> = []
    private var ids: Set<String> = []

    /// A file that starts a new shot, and has to be looked into before the shot has a name.
    struct New: Sendable { fileprivate let place: Place; let file: CardFile }
    enum Placed { case new(New), partner(id: String?), twice }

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
        return .new(New(place: place, file: file))
    }

    /// The name of a shot is the file’s name with the moment on the camera’s clock: the same in any
    /// reader and time zone, whether or not the partner is still there, and different on two cards
    /// that both hold a DSCF0001.
    mutating func finish(_ new: New, _ head: PictureFile.Head) -> CardPhoto {
        let file = new.file
        var id = CardPhoto.prefix + file.base
        if let stamp = head.stamp { id += ":" + stamp } else {
            // The file’s own time is written in local time, so only what no time zone changes is used.
            let time = file.modified.map { Int($0.timeIntervalSince1970) % 900 / 2 } ?? 0
            id += ":" + "\(file.folder.split(separator: "/").last ?? "")/\(file.size)/\(time)"
        }
        if file.kind == .video { id += ":video" }
        // The same shot once more on this card: a copy in another folder, or a third file.
        if !ids.insert(id).inserted {
            id += ":" + "\(file.folder.split(separator: "/").last ?? "")/\(file.name)"
            ids.insert(id)
        }
        var open = places[new.place]!
        open.id = id
        places[new.place] = open
        var photo = Photo(id: id, date: head.date ?? file.modified ?? .distantPast, coordinate: head.coordinate, zone: head.zone)
        if head.width > 0, head.height > 0 { (photo.width, photo.height) = (head.width, head.height) }
        photo.isVideo = file.kind == .video
        photo.duration = head.duration
        return CardPhoto(photo: photo, raw: open.raw, still: open.still, video: open.video, hasOwnDate: head.stamp != nil)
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
