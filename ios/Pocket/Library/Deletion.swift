import Photos

/// What one of the two Delete choices would take from Photos, and what the app says about it.
struct Removal: Equatable, Sendable {
    enum What: Sendable { case no, noAndUnmarked }

    var what: What
    var no: Set<String>
    var unmarked: Set<String> = []
    /// Photos with these marks that Photos lets no app delete, as synced or shared ones. They are left out.
    var locked = 0
    /// Some of these pictures have not been looked at, and may be receipts that the grid hides once they are.
    var isWaiting = false

    var ids: Set<String> { no.union(unmarked) }

    /// The choices that would delete something. A photo counts once Photos has said whether it can be deleted.
    static func choices(among photos: [Photo], marks: [String: Decision], canDelete: [String: Bool], isWaiting: Bool = false) -> [Removal] {
        var no = Removal(what: .no, no: []), both = Removal(what: .noAndUnmarked, no: [], isWaiting: isWaiting)
        for photo in photos where marks[photo.id] != .yes {
            guard let isFree = canDelete[photo.id] else { continue }
            if marks[photo.id] == .no {
                if isFree { no.no.insert(photo.id); both.no.insert(photo.id) } else { no.locked += 1; both.locked += 1 }
            } else {
                if isFree { both.unmarked.insert(photo.id) } else { both.locked += 1 }
            }
        }
        // Without an unmarked photo the second choice would be the first one again.
        return (no.no.isEmpty ? [] : [no]) + (both.unmarked.isEmpty ? [] : [both])
    }
}

/// What deleting asks of Photos. Tests put something else in its place.
protocol PhotoRemover: Sendable {
    /// The photos the library has, each with whether it can be deleted.
    func canDelete(_ ids: [String]) async -> [String: Bool]
    func delete(_ ids: [String]) async throws
}

struct LibraryRemover: PhotoRemover {
    func canDelete(_ ids: [String]) async -> [String: Bool] { await PhotoLibrary.canDelete(ids) }
    func delete(_ ids: [String]) async throws { try await PhotoLibrary.delete(ids) }
}

@MainActor struct Deletion {
    var library: any PhotoRemover = LibraryRemover()

    /// Deletes exactly the photos that the words were about, or none if they would be others by now. Returns
    /// what to say, and nothing after a Cancel. What counts as deleted is what the library no longer has.
    func run(_ said: Removal, in scan: Scan, _ model: PocketModel) async -> String? {
        guard !scan.isDeleting else { return nil }
        scan.isDeleting = true
        defer { scan.isDeleting = false }
        let ids = Array(said.ids), can = await library.canDelete(ids)
        guard !said.isWaiting, scan.removals(model.decisions).contains(said), ids.allSatisfy({ can[$0] == true }) else { return Removal.changed }
        var failure: Int?
        do { try await library.delete(ids) } catch PHPhotosError.userCancelled { return nil } catch { failure = (error as NSError).code }
        let gone = said.ids.subtracting(await library.canDelete(ids).keys)
        if !gone.isEmpty {
            model.forgetSteps(of: gone)
            scan.remove(gone)
        }
        if gone == said.ids { model.reached(.firstFinish) }
        return said.result(deleted: gone.count, failure: failure)
    }
}

/// The words.
extension Removal {
    static let changed = "The photos have changed. Nothing was deleted."

    private static func photos(_ count: Int) -> String { count == 1 ? "1 photo" : "\(count) photos" }

    var name: String { what == .no ? "Delete No" : "Delete No and Unmarked" }

    /// Under the name in the menu. An album could be taken for the only place the photos go from.
    func detail(inAlbum: Bool) -> String {
        if isWaiting { return "Still reading pictures" }
        let count = switch what {
        case .no: inAlbum ? "\(no.count) from Photos, not only the album" : Self.photos(no.count)
        case .noAndUnmarked: (no.isEmpty ? "" : "\(no.count) No, ") + "\(unmarked.count) Unmarked"
        }
        return locked == 0 ? count : count + ". \(locked) can’t be deleted"
    }

    var question: String { ids.count == 1 ? "Delete 1 Photo?" : "Delete \(ids.count) Photos?" }

    func explanation(inAlbum: Bool) -> String {
        "\(no.count) marked No, \(unmarked.count) unmarked. " + (ids.count == 1 ? "It is" : "They are") + " deleted from Photos" + (inAlbum ? ", not only from this album." : ".")
            + (locked == 0 ? "" : " \(locked) more can’t be deleted.")
    }

    func result(deleted: Int, failure: Int?) -> String {
        guard deleted > 0 else { return "Nothing was deleted. " + (failure.map { "Photos reported error \($0)." } ?? "Photos still has the photos.") }
        return "Deleted " + (deleted < ids.count ? "\(deleted) of \(Self.photos(ids.count))" : Self.photos(deleted)) + ". "
            + (deleted == 1 ? "It stays" : "They stay") + " in Recently Deleted in Photos for 30 days."
            + (locked == 0 ? "" : " \(locked) can’t be deleted.")
    }
}
