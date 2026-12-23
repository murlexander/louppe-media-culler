import Photos

/// Everything Pocket asks of the Photos library. The only thing it ever writes is an album.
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
                isScreenshot: asset.mediaSubtypes.contains(.photoScreenshot), isFavorite: asset.isFavorite))
        }
        return photos
    }

    static func allPhotos() -> [Photo] { photos(PHAsset.fetchAssets(with: imageOptions())) }

    private static func collection(_ id: String) -> PHAssetCollection? {
        PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [id], options: nil).firstObject
    }

    static func photos(inAlbum id: String) -> [Photo] {
        guard let album = collection(id) else { return [] }
        return photos(PHAsset.fetchAssets(in: album, options: imageOptions()))
    }

    /// The photo identifiers of an album in the album's own order.
    static func order(ofAlbum id: String) -> [String] {
        guard let album = collection(id) else { return [] }
        var ids: [String] = []
        PHAsset.fetchAssets(in: album, options: nil).enumerateObjects { asset, _, _ in ids.append(asset.localIdentifier) }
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

    struct AlbumError: LocalizedError {
        var errorDescription: String? { "Photos did not make the album." }
    }

    /// Adds photos in the given order, leaving out those already there. Returns the album and how many were new.
    static func add(_ ids: [String], to target: AlbumTarget) async throws -> (album: String, added: Int) {
        let assets = PhotoAssets.fetch(ids)
        var ordered = ids.compactMap { assets[$0] }
        var existing: PHAssetCollection?
        if case .existing(let id) = target {
            guard let album = collection(id) else { throw AlbumError() }
            existing = album
            let present = Set(order(ofAlbum: id))
            ordered.removeAll { present.contains($0.localIdentifier) }
        }
        let made = Placeholder()
        let additions = ordered
        let album = existing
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
        guard let id = album?.localIdentifier ?? made.id else { throw AlbumError() }
        return (id, additions.count)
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
