import Foundation

/// The files one photo consists of. A RAW with a JPEG of the same name is one photo with both.
struct FileKind: Hashable, Sendable {
    var hasRaw = false
    /// The other file, or the only one: JPEG, HEIF, PNG.
    var still: String?
    /// For a video: MOV, MP4.
    var video: String?

    var isPair: Bool { hasRaw && still != nil }

    init(hasRaw: Bool = false, still: String? = nil, video: String? = nil) {
        (self.hasRaw, self.still, self.video) = (hasRaw, still, video)
    }

    /// The same name for .jpg and .jpeg, and for the .hif of a camera and the .heic of a phone.
    static func name(ofType type: String) -> String {
        switch type.lowercased() {
        case "jpg", "jpeg": "JPEG"
        case "hif", "heif", "heic": "HEIF"
        case "tif", "tiff": "TIFF"
        case "mp4", "m4v": "MP4"
        default: type.uppercased()
        }
    }

    /// In a list that also has pairs, a photo with one file says that it has no other.
    func name(besidePairs: Bool) -> String {
        if let video { return video }
        guard let still else { return besidePairs ? "RAW only" : "RAW" }
        return hasRaw ? "RAW + \(still)" : besidePairs ? "\(still) only" : still
    }

    /// Pairs first, then RAW, then the others by name, and videos last.
    static func comesFirst(_ a: FileKind, _ b: FileKind) -> Bool {
        func rank(_ kind: FileKind) -> Int { kind.video != nil ? 3 : kind.isPair ? 0 : kind.hasRaw ? 1 : 2 }
        return rank(a) == rank(b) ? (a.still ?? a.video ?? "") < (b.still ?? b.video ?? "") : rank(a) < rank(b)
    }
}

/// What the grid shows of a source. Nothing chosen is everything.
struct GridFilter: Equatable, Sendable {
    /// One of these at a time, and of the file types as many as he likes.
    enum What: Hashable, Sendable {
        case all, photos, videos, kinds(Set<FileKind>)
        /// All of them together with the pictures that no camera took.
        case everything
    }

    enum Mark: CaseIterable, Sendable {
        case unmarked, yes, no

        init(_ decision: Decision?) { self = decision == .yes ? .yes : decision == .no ? .no : .unmarked }
    }

    var what = What.all
    var mark: Mark?

    var isOn: Bool { self != GridFilter() }
    /// The file types chosen.
    var chosen: Set<FileKind> { if case .kinds(let kinds) = what { kinds } else { [] } }

    /// A second tap on what is chosen goes back.
    mutating func toggle(_ what: What) { self.what = self.what == what ? .all : what }
    /// The types add up. Without any of them it is all again.
    mutating func toggle(_ kind: FileKind) {
        let rest = chosen.symmetricDifference([kind])
        what = rest.isEmpty ? .all : .kinds(rest)
    }
    mutating func toggle(_ mark: Mark) { self.mark = self.mark == mark ? nil : mark }
}

/// How many photos each choice would show, given the other one: with Videos chosen, the count at Yes
/// is that of the videos marked Yes.
struct FilterCounts: Equatable, Sendable {
    /// What is there without any filter.
    var total = 0
    /// What passes the filter as the marks are now.
    var matching = 0
    var photos = 0, videos = 0
    var kinds: [FileKind: Int] = [:]
    var marks: [GridFilter.Mark: Int] = [:]
    /// Pictures that no camera took, whether or not they are shown.
    var hidden: [PhotoKind: Int] = [:]
    var hiddenCount: Int { hidden.values.reduce(0, +) }
    /// What the source holds, whatever is chosen. A choice stays in its place when its count falls to 0.
    var hasPhotos = false, hasVideos = false
    var allKinds: Set<FileKind> = []

    /// The types chosen now.
    var chosen: Set<FileKind> = []

    /// A choice between photos and videos needs both.
    var offersMedia: Bool { hasPhotos && hasVideos }
    /// The file types, photos and videos together, so that JPEG can be chosen with MOV. Not where each of the two
    /// has one type, which Photos and Videos already name. The chosen ones are always among them, or there would
    /// be no way back from one.
    var offeredKinds: [FileKind] {
        let videos = allKinds.count { $0.video != nil }, photos = allKinds.count - videos
        return (photos > 1 || videos > 1 ? allKinds.union(chosen) : chosen).sorted(by: FileKind.comesFirst)
    }
    var hasPairs: Bool { allKinds.contains(where: \.isPair) }
}

struct Filtered: Equatable, Sendable {
    var shown: [Photo] = []
    /// Of those, the ones that only a mark since then has brought in.
    var arrived: [String] = []
    var counts = FilterCounts()

    init() {}

    /// `marks` are the decisions now, and `settled` those at the time the filter was chosen. A photo that
    /// passes with either is shown, so a mark never makes one vanish under the finger, and a mark that
    /// is taken back brings its photo in. The counts go by the marks as they are now.
    /// Those in `kept` are shown whatever has changed.
    init(_ photos: [Photo], _ filter: GridFilter, marks: [String: Decision], settled: [String: Decision], keeping kept: Set<String> = [],
         kinds: [String: FileKind] = [:], readings: [String: PhotoReading] = [:]) {
        shown.reserveCapacity(photos.count)
        let chosen = filter.chosen
        counts.chosen = chosen
        // This runs over every photo at every mark, so nothing is looked up twice, and photos of the same
        // type, which mostly follow each other, are counted together.
        var unmarked = 0, yes = 0, no = 0, run: (kind: FileKind, passing: Int)?, last: (kind: FileKind?, isChosen: Bool) = (nil, false)
        func close() {
            guard let run else { return }
            counts.allKinds.insert(run.kind)
            if run.passing > 0 { counts.kinds[run.kind, default: 0] += run.passing }
        }
        for photo in photos {
            let picture = CameraFilter.kind(of: photo, reading: readings.isEmpty ? nil : readings[photo.id] ?? readings[CardPhoto.shot(of: photo.id)])
            let decision = marks[photo.id], before = settled[photo.id]
            // A picture marked Yes counts as a photo: a wrong guess must never make a pick disappear.
            let isCamera = picture == .camera || decision == .yes, wasCamera = picture == .camera || before == .yes
            let kind = photo.files ?? (kinds.isEmpty ? nil : kinds[photo.id]), mark = GridFilter.Mark(decision)
            if !chosen.isEmpty, kind != last.kind { last = (kind, kind.map(chosen.contains) == true) }
            let passes = filter.mark == nil || filter.mark == mark
            func belongs(_ isCamera: Bool) -> Bool {
                switch filter.what {
                case .all: isCamera
                case .photos: isCamera && !photo.isVideo
                case .videos: isCamera && photo.isVideo
                case .kinds: isCamera && last.isChosen
                case .everything: true
                }
            }
            if isCamera {
                counts.total += 1
                if photo.isVideo { counts.hasVideos = true } else { counts.hasPhotos = true }
                if let kind {
                    if run?.kind != kind { close(); run = (kind, 0) }
                    if passes { run!.passing += 1 }
                }
                if passes { if photo.isVideo { counts.videos += 1 } else { counts.photos += 1 } }
            } else {
                counts.hidden[picture, default: 0] += 1
            }
            if belongs(isCamera) {
                switch mark {
                case .unmarked: unmarked += 1
                case .yes: yes += 1
                case .no: no += 1
                }
                if passes { counts.matching += 1 }
            }
            let stayed = belongs(wasCamera) && (filter.mark == nil || filter.mark == GridFilter.Mark(before))
            let arrives = !stayed && belongs(isCamera) && passes
            guard stayed || arrives || kept.contains(photo.id) else { continue }
            shown.append(photo)
            if arrives { arrived.append(photo.id) }
        }
        close()
        for (mark, count) in [(GridFilter.Mark.unmarked, unmarked), (.yes, yes), (.no, no)] where count > 0 { counts.marks[mark] = count }
    }
}

/// What the filter is called on screen.
extension GridFilter {
    static func name(_ mark: Mark) -> String {
        switch mark {
        case .unmarked: "Unmarked"
        case .yes: "Marked Yes"
        case .no: "Marked No"
        }
    }

    /// HEIF, JPEG and MOV.
    private static func names(_ names: [String]) -> String {
        names.count < 2 ? names.first ?? "" : names.dropLast().joined(separator: ", ") + " and " + names.last!
    }

    func name(besidePairs: Bool) -> String {
        let thing: String? = switch what {
        case .all: nil
        case .photos: "photos"
        case .videos: "videos"
        case .kinds(let kinds): Self.names(kinds.sorted(by: FileKind.comesFirst).map { $0.name(besidePairs: besidePairs) })
        case .everything: "photos and hidden pictures"
        }
        guard let thing else { return mark.map(Self.name) ?? "" }
        let start = thing.prefix(1).uppercased() + thing.dropFirst()
        return switch mark {
        case nil: start
        case .unmarked: "Unmarked \(thing)"
        case .yes: "\(start) marked Yes"
        case .no: "\(start) marked No"
        }
    }
}
