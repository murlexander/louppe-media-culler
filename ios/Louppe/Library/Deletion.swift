import Photos

/// What Photos says about deleting one photo.
struct Deletable: Equatable, Sendable {
    /// Photos lets no app delete synced and shared photos.
    var isFree: Bool
    /// The other shots of the burst that this photo is the cover of. Asked to delete a cover, iOS deletes the
    /// whole burst. Asked for another shot of it, only that one.
    var brings: Set<String> = []
}

/// What one of the Delete choices would take from Photos, and what the app says about it.
struct Removal: Equatable, Sendable {
    /// `chosen` are photos he pointed at one by one in the viewer, whatever their marks.
    enum What: Sendable { case no, noAndUnmarked, chosen }

    var what: What
    var no: Set<String>
    var unmarked: Set<String> = []
    var chosen: Set<String> = []
    /// Which of all these are videos.
    var videos: Set<String> = []
    /// Photos with these marks that Photos lets no app delete, as synced or shared ones. They are left out.
    var locked = 0
    /// Covers of bursts of which another shot is to stay. They are left out, or iOS would delete that shot too.
    var covers = 0
    /// Some of these pictures have not been looked at, and may be receipts that the grid hides once they are.
    var isWaiting = false

    var ids: Set<String> { no.union(unmarked).union(chosen) }

    /// Those he pointed at himself. A photo that Photos has not answered for counts as one that can't go.
    static func of(_ photos: [Photo], canDelete: [String: Deletable]) -> Removal {
        let free = photos.filter { canDelete[$0.id]?.isFree == true }
        var removal = Removal(what: .chosen, no: [], chosen: Set(free.map(\.id)), videos: videos(photos), locked: photos.count - free.count)
        removal.spareBursts(canDelete)
        return removal
    }

    static func videos(_ photos: [Photo]) -> Set<String> { Set(photos.lazy.filter(\.isVideo).map(\.id)) }

    /// The choices that would delete something. A photo counts once Photos has said whether it can be deleted.
    static func choices(among photos: [Photo], marks: [String: Decision], canDelete: [String: Deletable], isWaiting: Bool = false) -> [Removal] {
        var no = Removal(what: .no, no: []), both = Removal(what: .noAndUnmarked, no: [], isWaiting: isWaiting)
        (no.videos, both.videos) = (videos(photos), videos(photos))
        for photo in photos where marks[photo.id] != .yes {
            guard let isFree = canDelete[photo.id]?.isFree else { continue }
            if marks[photo.id] == .no {
                if isFree { no.no.insert(photo.id); both.no.insert(photo.id) } else { no.locked += 1; both.locked += 1 }
            } else {
                if isFree { both.unmarked.insert(photo.id) } else { both.locked += 1 }
            }
        }
        no.spareBursts(canDelete)
        both.spareBursts(canDelete)
        // Without an unmarked photo the second choice would be the first one again. A choice of which only
        // covers are left stands there without effect and says why.
        return (no.no.isEmpty && no.covers == 0 ? [] : [no]) + (both.unmarked.isEmpty && !(both.no.isEmpty && both.covers > no.covers) ? [] : [both])
    }

    /// Leaves out each cover whose burst would not go as a whole.
    private mutating func spareBursts(_ canDelete: [String: Deletable]) {
        while true {
            let ids = ids, kept = ids.filter { !(canDelete[$0]?.brings ?? []).isSubset(of: ids) }
            guard !kept.isEmpty else { return }
            no.subtract(kept)
            unmarked.subtract(kept)
            chosen.subtract(kept)
            covers += kept.count
        }
    }

    /// What Photos is asked for: of a burst that goes as a whole only the cover, so that its question names
    /// the same number as the app.
    static func request(for ids: Set<String>, _ canDelete: [String: Deletable]) -> [String] {
        var brought: Set<String> = []
        for id in ids.sorted() where !brought.contains(id) { brought.formUnion(canDelete[id]?.brings ?? []) }
        return ids.subtracting(brought).sorted()
    }
}

/// What deleting asks of Photos. Tests put something else in its place.
protocol PhotoRemover: Sendable {
    /// The photos the library has, each with whether it can be deleted and what goes with it.
    func canDelete(_ ids: [String]) async -> [String: Deletable]
    func delete(_ ids: [String]) async throws
}

struct LibraryRemover: PhotoRemover {
    func canDelete(_ ids: [String]) async -> [String: Deletable] { await PhotoLibrary.canDelete(ids) }
    func delete(_ ids: [String]) async throws { try await PhotoLibrary.delete(ids) }
}

@MainActor struct Deletion {
    var library: any PhotoRemover = LibraryRemover()

    /// Deletes exactly the photos that the words were about, or none if they would be others by now. Returns
    /// what to say, and nothing after a Cancel. What counts as deleted is what the library no longer has.
    func run(_ said: Removal, in scan: Scan, _ model: LouppeModel) async -> String? {
        guard !scan.isDeleting else { return nil }
        scan.isDeleting = true
        defer { scan.isDeleting = false }
        return await ask(said, in: scan, model)
    }

    private func ask(_ said: Removal, in scan: Scan, _ model: LouppeModel) async -> String? {
        let ids = Array(said.ids), can = await library.canDelete(ids)
        scan.learn(can)
        // While his earlier marks cannot be read, a photo marked Yes would pass for an unmarked one.
        guard said.what == .chosen || !model.isWaitingForFile && !said.isWaiting && scan.removals(model.decisions).contains(said), ids.allSatisfy({ can[$0]?.isFree == true && can[$0]!.brings.isSubset(of: said.ids) }) else { return Removal.changed }
        var failure: Int?
        do { try await library.delete(Removal.request(for: said.ids, can)) } catch PHPhotosError.userCancelled { return nil } catch { failure = (error as NSError).code }
        let gone = said.ids.subtracting(await library.canDelete(ids).keys)
        if !gone.isEmpty {
            model.forgetSteps(of: gone)
            scan.remove(gone)
        }
        if gone == said.ids { model.reached(.firstFinish) }
        return said.result(deleted: gone.count, failure: failure)
    }
}

extension Deletion {
    /// Deletes what he threw out in the viewer, all with one question. What stays comes back to the grid, marked No.
    /// While iOS still asks about another photo this does nothing, and the grid calls it again after that.
    func runDropped(in scan: Scan, _ model: LouppeModel) async -> String? {
        guard !scan.isDeleting, !scan.dropped.isEmpty else { return nil }
        scan.isDeleting = true
        defer {
            scan.endDrops()
            scan.isDeleting = false
        }
        let ids = Set(scan.dropped.map(\.id)), can = await library.canDelete(Array(ids))
        scan.learn(can)
        // Photos may have lost some of them meanwhile, as on another device. Those need no question.
        let photos = scan.source.photos.filter { ids.contains($0.id) && can[$0.id] != nil }, removal = Removal.of(photos, canDelete: can)
        if removal.ids.isEmpty { return photos.isEmpty ? nil : removal.result(deleted: 0, failure: nil) }
        return await ask(removal, in: scan, model)
    }

    /// Why this photo can't be deleted, alone or with those thrown out before it. Nil when it can.
    func refusal(of photo: Photo, dropping: Bool, in scan: Scan) async -> String? {
        scan.learn(await library.canDelete([photo.id]))
        let out = dropping ? Set(scan.dropped.map(\.id)) : [], before = scan.source.photos.filter { out.contains($0.id) }
        return Removal.of(before + [photo], canDelete: scan.canDelete).ids.contains(photo.id) ? nil : Removal.of([photo], canDelete: scan.canDelete).refusal
    }
}

/// The words.
extension Removal {
    static let changed = "The photos have changed. Nothing was deleted."

    /// So many of them, by what they are.
    private func photos(_ count: Int) -> String {
        let moving = ids.intersection(videos).count, thing = moving == 0 ? "photo" : moving == ids.count ? "video" : "item"
        return count == 1 ? "1 \(thing)" : "\(count) \(thing)s"
    }

    var name: String { what == .no ? "Delete No" : "Delete No and Unmarked" }

    /// Why a photo he pointed at stays.
    var refusal: String? {
        guard ids.isEmpty else { return nil }
        return covers > 0 ? "This is the cover of a burst. iOS would delete the whole burst with it." : "Photos lets no app delete this one."
    }

    /// Under the name in the menu. An album could be taken for the only place the photos go from.
    func detail(inAlbum: Bool) -> String {
        if isWaiting { return "Still reading pictures" }
        if ids.isEmpty { return "iOS would delete the whole burst" }
        let count = switch what {
        case .no, .chosen: inAlbum ? "\(ids.count) from Photos, not only the album" : photos(ids.count)
        case .noAndUnmarked: (no.isEmpty ? "" : "\(no.count) No, ") + "\(unmarked.count) Unmarked"
        }
        return count + (locked == 0 ? "" : ". \(locked) can’t be deleted") + (covers == 0 ? "" : covers == 1 ? ". 1 burst cover stays" : ". \(covers) burst covers stay")
    }

    var question: String { "Delete \(photos(ids.count).capitalized)?" }

    func explanation(inAlbum: Bool) -> String {
        "\(no.count) marked No, \(unmarked.count) unmarked. " + (ids.count == 1 ? "It is" : "They are") + " deleted from Photos" + (inAlbum ? ", not only from this album." : ".")
            + (locked == 0 ? "" : " \(locked) more can’t be deleted.") + stay
    }

    private var stay: String {
        covers == 0 ? "" : covers == 1 ? " 1 burst cover stays, because iOS would delete the rest of its burst with it." : " \(covers) burst covers stay, because iOS would delete the rest of their bursts with them."
    }

    func result(deleted: Int, failure: Int?) -> String {
        guard deleted > 0 else { return "Nothing was deleted. " + (failure.map { "Photos reported error \($0)." } ?? "Photos still has \(ids.count == 1 ? "it" : "them").") }
        return "Deleted " + (deleted < ids.count ? "\(deleted) of \(photos(ids.count))" : photos(deleted)) + ". "
            + (deleted == 1 ? "It stays" : "They stay") + " in Recently Deleted in Photos for 30 days."
            + (locked == 0 ? "" : " \(locked) can’t be deleted.") + stay
    }
}
