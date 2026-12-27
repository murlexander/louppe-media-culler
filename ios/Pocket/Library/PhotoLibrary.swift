import Photos
import UniformTypeIdentifiers

/// Everything Pocket asks of the Photos library. It writes albums, and deletes the photos he tells it to.
enum PhotoLibrary {
    struct Album: Identifiable, Hashable, Sendable {
        let id: String
        let title: String
        let count: Int
        let cover: String?
        var canAdd: Bool
        /// When its newest photo was taken.
        var end: Date?
    }

    /// Albums that stand together under one name: his own, those of one folder, shared ones or media types.
    struct Shelf: Identifiable, Hashable, Sendable {
        let id: String
        let title: String
        var albums: [Album]
    }

    private static func imageOptions() -> PHFetchOptions {
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.image.rawValue)
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
        // Photos shows one shot of a burst. The choice among the others is what this app is for.
        options.includeAllBurstAssets = true
        return options
    }

    private static func photos(_ result: PHFetchResult<PHAsset>) -> [Photo] {
        var photos: [Photo] = []
        photos.reserveCapacity(result.count)
        result.enumerateObjects { asset, _, _ in
            photos.append(Photo(
                id: asset.localIdentifier, date: asset.creationDate ?? .distantPast,
                coordinate: asset.location.map { Coordinate(latitude: $0.coordinate.latitude, longitude: $0.coordinate.longitude) },
                width: asset.pixelWidth, height: asset.pixelHeight,
                isScreenshot: asset.mediaSubtypes.contains(.photoScreenshot), isFavorite: asset.isFavorite,
                burst: asset.burstIdentifier, modified: asset.modificationDate))
        }
        return photos
    }

    /// By date, the oldest first.
    static func allPhotos() -> [Photo] { photos(PHAsset.fetchAssets(with: imageOptions())) }

    /// What files photos consist of, as Photos tells it without opening or downloading one. It says the
    /// type of the picture shown, so only RAWs and edited photos need a look at their list of files.
    @concurrent static func fileKinds(of ids: [String]) async -> [String: FileKind] {
        var kinds: [String: FileKind] = [:], raws: Set<String> = []
        let options = PHFetchOptions()
        options.includeAllBurstAssets = true
        if let album = PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: .smartAlbumRAW, options: nil).firstObject {
            PHAsset.fetchAssets(in: album, options: options).enumerateObjects { asset, _, _ in raws.insert(asset.localIdentifier) }
        }
        for start in stride(from: 0, to: ids.count, by: 500) {
            await Foreground.shared.waitForUse()
            guard !Task.isCancelled else { return kinds }
            for (id, asset) in PhotoAssets.fetch(Array(ids[start..<min(start + 500, ids.count)])) {
                var types = [asset.contentType]
                if raws.contains(id) || asset.hasAdjustments || types[0].conforms(to: .rawImage) {
                    types = PHAssetResource.assetResources(for: asset).filter { $0.type == .photo || $0.type == .alternatePhoto }.map(\.contentType)
                }
                let still = types.first { !$0.conforms(to: .rawImage) }.map { FileKind.name(ofType: $0.preferredFilenameExtension ?? $0.identifier) }
                kinds[id] = FileKind(hasRaw: types.contains { $0.conforms(to: .rawImage) }, still: still)
            }
        }
        return kinds
    }

    private static func collection(_ id: String) -> PHAssetCollection? {
        PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [id], options: nil).firstObject
    }

    static func photos(inAlbum id: String) -> [Photo] {
        guard let album = collection(id) else { return [] }
        let found = photos(PHAsset.fetchAssets(in: album, options: imageOptions()))
        // An album holds one shot of a burst. The others come from the library.
        let bursts = Set(found.compactMap(\.burst))
        guard !bursts.isEmpty else { return found }
        let present = Set(found.map(\.id))
        let others = bursts.flatMap { photos(PHAsset.fetchAssets(withBurstIdentifier: $0, options: imageOptions())) }.filter { !present.contains($0.id) }
        return (found + others).sorted { $0.date < $1.date }
    }

    /// The photo identifiers of an album in the album's own order.
    static func order(ofAlbum id: String) -> [String] {
        guard let album = collection(id) else { return [] }
        var ids: [String] = []
        let options = PHFetchOptions()
        options.includeAllBurstAssets = true
        PHAsset.fetchAssets(in: album, options: options).enumerateObjects { asset, _, _ in ids.append(asset.localIdentifier) }
        return ids
    }

    /// Counts the photos of an album. Videos do not count, because trips and albums show only photos. They
    /// are fetched all the same: asked for photos alone, Photos goes through the whole library for each album.
    private static func album(_ collection: PHAssetCollection) -> Album {
        let options = imageOptions()
        options.predicate = nil
        let assets = PHAsset.fetchAssets(in: collection, options: options), count = assets.countOfAssets(with: .image)
        var cover: PHAsset?
        if count > 0 {
            // The cover he sees in Photos, unless that is a video.
            if collection.assetCollectionType == .album { cover = PHAsset.fetchKeyAssets(in: collection, options: nil)?.firstObject }
            if cover?.mediaType != .image { cover = nil }
            if cover == nil { assets.enumerateObjects(options: .reverse) { asset, _, stop in if asset.mediaType == .image { cover = asset; stop.pointee = true } } }
        }
        return Album(id: collection.localIdentifier, title: collection.localizedTitle ?? "Untitled", count: count,
                     cover: cover?.localIdentifier, canAdd: collection.canPerform(.addContent), end: collection.endDate ?? assets.lastObject?.creationDate)
    }

    private static func albums(_ type: PHAssetCollectionType, _ subtype: PHAssetCollectionSubtype) -> [PHAssetCollection] {
        var found: [PHAssetCollection] = []
        PHAssetCollection.fetchAssetCollections(with: type, subtype: subtype, options: nil).enumerateObjects { album, _, _ in found.append(album) }
        return found
    }

    /// Favorites and his own albums in the order of Photos, then each folder with what lies in it. A folder
    /// inside another one says where it is.
    static func ownShelves() -> [Shelf] {
        func open(_ children: PHFetchResult<PHCollection>, _ id: String, _ title: String, isFolder: Bool) -> [Shelf] {
            var shelf = Shelf(id: id, title: title, albums: []), folders: [Shelf] = []
            children.enumerateObjects { child, _, _ in
                if let collection = child as? PHAssetCollection {
                    shelf.albums.append(album(collection))
                } else if let folder = child as? PHCollectionList {
                    let name = folder.localizedTitle ?? "Untitled"
                    folders += open(PHCollection.fetchCollections(in: folder, options: nil), folder.localIdentifier, isFolder ? "\(title) › \(name)" : name, isFolder: true)
                }
            }
            return [shelf] + folders
        }
        var shelves = open(PHCollection.fetchTopLevelUserCollections(with: nil), "own", "My Albums", isFolder: false)
        // With access to selected photos only, Photos names the albums they are in, but not their order or folders.
        let known = Set(shelves.flatMap(\.albums).map(\.id))
        shelves[0].albums += albums(.album, .albumRegular).filter { !known.contains($0.localIdentifier) }.map(album)
        shelves[0].albums.insert(contentsOf: albums(.smartAlbum, .smartAlbumFavorites).map(album), at: 0)
        return shelves
    }

    /// The media types that can hold photos. Screenshots are left out, because the grid hides them.
    private static let mediaTypes: Set<PHAssetCollectionSubtype> = [
        .smartAlbumSelfPortraits, .smartAlbumLivePhotos, .smartAlbumDepthEffect, .smartAlbumLongExposures, .smartAlbumPanoramas,
        .smartAlbumBursts, .smartAlbumSpatial, .smartAlbumRAW, .smartAlbumAnimated,
    ]

    /// Every album Photos lets an app see. There is no way to its People. Picks only ever go into his own,
    /// since what is added to a shared album is sent to others.
    static func shelves() -> (own: [Shelf], others: [Shelf]) {
        let own = ownShelves()
        // A computer puts albums here by cable. They are in no list of his own.
        let synced = [PHAssetCollectionSubtype.albumSyncedAlbum, .albumSyncedEvent, .albumSyncedFaces, .albumImported].flatMap { albums(.album, $0) }
        return (own, [
            Shelf(id: "shared", title: "Shared Albums", albums: albums(.album, .albumCloudShared).map(album)),
            Shelf(id: "synced", title: "From My Mac", albums: synced.map(album)),
            Shelf(id: "types", title: "Media Types", albums: albums(.smartAlbum, .any).filter { mediaTypes.contains($0.assetCollectionSubtype) }.map(album)),
        ])
    }

    /// How many of these photos are in an album. An album holds one shot of a burst and stands for all of
    /// them, so `bursts` names the burst of each photo that has one.
    static func count(of ids: [String], bursts: [String: String], inAlbum id: String) -> Int {
        guard let album = collection(id) else { return 0 }
        let options = imageOptions()
        let names = Set(ids.compactMap { bursts[$0] })
        options.predicate = NSCompoundPredicate(orPredicateWithSubpredicates: [
            NSPredicate(format: "localIdentifier IN %@", ids), NSPredicate(format: "burstIdentifier IN %@", Array(names)),
        ])
        var found: Set<String> = [], present: Set<String> = []
        PHAsset.fetchAssets(in: album, options: options).enumerateObjects { asset, _, _ in
            found.insert(asset.localIdentifier)
            if let burst = asset.burstIdentifier { present.insert(burst) }
        }
        return ids.count { found.contains($0) || bursts[$0].map(present.contains) == true }
    }

    enum AlbumTarget: Hashable, Sendable { case existing(String), new(String) }

    enum AlbumError: LocalizedError {
        case notMade, gone, photosGone

        var errorDescription: String? {
            switch self {
            case .notMade: "Photos did not make the album."
            case .gone: "This album is no longer in Photos."
            case .photosGone: "These photos are no longer in your library."
            }
        }
    }

    /// What adding did, counted from the album afterwards.
    struct Added: Equatable, Sendable {
        var album: String
        var added: Int
        /// In the album before.
        var present: Int
        /// No longer in the library.
        var missing: Int
        /// Whether the picks follow each other in the album as they do in the post.
        var isInOrder: Bool
    }

    /// Those of his own albums that photos can be added to, with the newest photos first.
    static func addable(_ shelves: [Shelf]) -> [Album] {
        newestFirst(shelves.flatMap(\.albums).filter(\.canAdd))
    }

    static func newestFirst(_ albums: [Album]) -> [Album] { albums.sorted { $0.end ?? .distantPast > $1.end ?? .distantPast } }

    /// The newest album of this name that photos can be added to.
    static func album(named title: String) -> Album? {
        addable(ownShelves()).first { $0.title.compare(title, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
    }

    /// Adds photos in the given order, leaving out those already there. Photos that are gone are
    /// counted, and when nothing is left no album is made.
    static func add(_ ids: [String], to target: AlbumTarget) async throws -> Added {
        let assets = PhotoAssets.fetch(ids)
        let found = ids.filter { assets[$0] != nil }
        guard !found.isEmpty else { throw AlbumError.photosGone }
        var existing: PHAssetCollection?
        var before: Set<String> = []
        if case .existing(let id) = target {
            guard let album = collection(id) else { throw AlbumError.gone }
            existing = album
            before = Set(order(ofAlbum: id))
        }
        let made = Placeholder()
        let additions = found.filter { !before.contains($0) }.compactMap { assets[$0] }
        let album = existing
        if album == nil || !additions.isEmpty {
            try await PHPhotoLibrary.shared().performChanges {
                let request: PHAssetCollectionChangeRequest?
                if let album {
                    request = PHAssetCollectionChangeRequest(for: album)
                } else if case .new(let title) = target {
                    request = .creationRequestForAssetCollection(withTitle: title)
                    made.id = request?.placeholderForCreatedAssetCollection.localIdentifier
                } else {
                    request = nil
                }
                request?.addAssets(additions as NSArray)
            }
        }
        guard let id = album?.localIdentifier ?? made.id else { throw AlbumError.notMade }
        let after = order(ofAlbum: id), picks = Set(found)
        return Added(album: id, added: Set(after).subtracting(before).intersection(picks).count, present: before.intersection(picks).count,
                     missing: ids.count - found.count, isInOrder: after.filter(picks.contains) == found)
    }

    // MARK: Deleting

    /// The photos the library has, each with whether it can be deleted. Synced and shared ones cannot.
    @concurrent static func canDelete(_ ids: [String]) async -> [String: Deletable] {
        let options = PHFetchOptions()
        options.includeAllBurstAssets = true
        options.includeHiddenAssets = true
        let isLimited = PHPhotoLibrary.authorizationStatus(for: .readWrite) == .limited
        return PhotoAssets.fetch(ids).mapValues { asset in
            var said = Deletable(isFree: asset.canPerform(.delete))
            guard asset.representsBurst, let burst = asset.burstIdentifier else { return said }
            PHAsset.fetchAssets(withBurstIdentifier: burst, options: options).enumerateObjects { other, _, _ in said.brings.insert(other.localIdentifier) }
            said.brings.remove(asset.localIdentifier)
            // With access to selected photos only, a burst may hold shots that the app does not see.
            if isLimited { said.brings.insert("unseen") }
            return said
        }
    }

    /// The one place where photos are deleted. iOS asks him first, with their number.
    static func delete(_ ids: [String]) async throws {
        let assets = Array(PhotoAssets.fetch(ids).values)
        try await PHPhotoLibrary.shared().performChanges { PHAssetChangeRequest.deleteAssets(assets as NSArray) }
    }

    // MARK: Names that hold on every device

    /// Photos' iCloud names. This looks in the library on the device and uses no network.
    static func cloudNames(of ids: [String]) -> [String: String] {
        PHPhotoLibrary.shared().cloudIdentifierMappings(forLocalIdentifiers: ids).compactMapValues { try? $0.get().stringValue }
    }

    /// The photos here that carry these iCloud names.
    static func localNames(of names: [String]) -> [String: String] {
        // Photos throws an exception that Swift cannot catch when a name is malformed.
        let names = names.filter { $0.wholeMatch(of: #/[0-9A-Fa-f-]{36}:\d+:[A-Za-z0-9+/=_-]+/#) != nil }.map(PHCloudIdentifier.init(stringValue:))
        let found = PHPhotoLibrary.shared().localIdentifierMappings(for: names)
        return Dictionary(found.compactMap { name, id in (try? id.get()).map { (name.stringValue, $0) } }) { first, _ in first }
    }

    private final class Placeholder: @unchecked Sendable { var id: String? }
}

/// Tells the app when the library changes underneath it.
final class LibraryObserver: NSObject, PHPhotoLibraryChangeObserver, Sendable {
    private let changed: @Sendable () -> Void

    init(changed: @escaping @Sendable () -> Void) {
        self.changed = changed
        super.init()
        PHPhotoLibrary.shared().register(self)
    }

    func photoLibraryDidChange(_ changeInstance: PHChange) { changed() }
}
