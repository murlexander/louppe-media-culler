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

    static func albums() -> [Album] {
        var albums: [Album] = []
        func add(_ result: PHFetchResult<PHAssetCollection>) {
            result.enumerateObjects { collection, _, _ in
                let assets = PHAsset.fetchAssets(in: collection, options: imageOptions())
                albums.append(Album(id: collection.localIdentifier, title: collection.localizedTitle ?? "Untitled", count: assets.count,
                                    cover: assets.lastObject?.localIdentifier, canAdd: collection.canPerform(.addContent)))
            }
        }
        add(PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: .smartAlbumFavorites, options: nil))
        let byDate = PHFetchOptions()
        byDate.sortDescriptors = [NSSortDescriptor(key: "endDate", ascending: false)]
        add(PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: byDate))
        return albums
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

    /// The newest album of this name that photos can be added to.
    static func album(named title: String) -> Album? {
        albums().first { $0.canAdd && $0.title.compare(title, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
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
    @concurrent static func canDelete(_ ids: [String]) async -> [String: Bool] { PhotoAssets.fetch(ids).mapValues { $0.canPerform(.delete) } }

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
