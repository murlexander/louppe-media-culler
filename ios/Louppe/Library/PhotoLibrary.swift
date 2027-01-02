import os
import Photos
import UniformTypeIdentifiers

/// Everything Louppe asks of the Photos library. It writes albums, and deletes the photos he tells it to.
enum PhotoLibrary {
    struct Album: Identifiable, Hashable, Codable, Sendable {
        let id: String
        let title: String
        let count: Int
        let cover: String?
        var canAdd: Bool
        /// When its newest photo was taken.
        var end: Date?
        /// Stands before the name of a media type.
        var symbol: String?

        var words: String { CardWords.count(count) }
    }

    /// Albums that stand together under one name: his own, those of one folder or shared ones.
    /// Photos calls a folder of albums a collection, and there may be others in it.
    struct Shelf: Identifiable, Hashable, Sendable {
        enum Entry: Identifiable, Hashable, Sendable {
            case album(Album), folder(Shelf)
            var id: String { switch self { case .album(let album): album.id; case .folder(let folder): folder.id } }
        }

        let id: String
        let title: String
        var entries: [Entry]

        /// All of them, also those in folders further down.
        var albums: [Album] { entries.flatMap { entry in switch entry { case .album(let album): [album]; case .folder(let folder): folder.albums } } }

        /// This folder, or one anywhere inside.
        func folder(_ id: String) -> Shelf? {
            if self.id == id { return self }
            for case .folder(let folder) in entries { if let found = folder.folder(id) { return found } }
            return nil
        }

        /// Without the albums that hold no photos, and without folders where that leaves nothing.
        var filled: Shelf? {
            let full = entries.compactMap { entry -> Entry? in
                switch entry {
                case .album(let album): album.count == 0 ? nil : entry
                case .folder(let folder): folder.filled.map(Entry.folder)
                }
            }
            return full.isEmpty ? nil : Shelf(id: id, title: title, entries: full)
        }
    }

    private static func options() -> PHFetchOptions {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
        // Photos shows one shot of a burst. The choice among the others is what this app is for.
        options.includeAllBurstAssets = true
        return options
    }

    private static func photos(_ result: PHFetchResult<PHAsset>) -> [Photo] { photos(result, 0..<result.count) }

    /// Photos hands out several blocks of one answer at the same time, and three lanes take under half as long as one.
    /// More are no quicker, and `enumerateObjects` lets only one in.
    private static func photos(_ result: PHFetchResult<PHAsset>, _ range: Range<Int>) -> [Photo] {
        let size = 500, blocks = (range.count + size - 1) / size
        let found = OSAllocatedUnfairLock(initialState: (next: 0, blocks: [[Photo]](repeating: [], count: blocks)))
        DispatchQueue.concurrentPerform(iterations: min(3, blocks)) { _ in
            while true {
                let index = found.withLock { state in state.next += 1; return state.next - 1 }
                guard index < blocks else { return }
                autoreleasepool {
                    let start = range.lowerBound + index * size
                    let photos = result.objects(at: IndexSet(integersIn: start..<min(range.upperBound, start + size))).compactMap(photo)
                    found.withLock { $0.blocks[index] = photos }
                }
            }
        }
        return found.withLock { Array($0.blocks.joined()) }
    }

    /// Nil for what is neither a photo nor a video.
    private static func photo(_ asset: PHAsset) -> Photo? {
        let isVideo = asset.mediaType == .video
        guard isVideo || asset.mediaType == .image else { return nil }
        return Photo(
            id: asset.localIdentifier, date: asset.creationDate ?? .distantPast,
            coordinate: asset.location.map { Coordinate(latitude: $0.coordinate.latitude, longitude: $0.coordinate.longitude) },
            width: asset.pixelWidth, height: asset.pixelHeight,
            isScreenshot: asset.mediaSubtypes.contains(isVideo ? .videoScreenRecording : .photoScreenshot), isFavorite: asset.isFavorite,
            burst: asset.burstIdentifier, modified: asset.modificationDate, isVideo: isVideo, duration: isVideo ? asset.duration : nil)
    }

    /// By date, the oldest first.
    static func allPhotos() -> [Photo] { photos(everything()) }

    static func everything() -> PHFetchResult<PHAsset> { PHAsset.fetchAssets(with: options()) }

    /// The same, with what tells later whether any of them has changed. Those known from last time are only brought
    /// up to date. Else they are read from the newest on. `newest` hears a few times what there is so far.
    static func allPhotos(noting memory: LibraryMemory, newest: ([Photo]) -> Void) -> (photos: [Photo], look: LibraryMemory.Look) {
        if let look = memory.look() {
            let all = look.photos.all
            var part = 2000
            while part < all.count { newest(all.suffix(part)); part *= 2 }
            return (all, look)
        }
        let changes = memory.changes, token = LibraryHistory.now, read = Date.now, all = everything()
        var found: [Photo] = [], first = all.count
        while first > 0 {
            let before = max(0, first - max(2000, all.count - first))
            found = photos(all, before..<first) + found
            first = before
            if first > 0 { newest(found) }
        }
        return (found, LibraryMemory.Look(changes: changes, photos: KeptLibrary.Photos(all: found, others: all.count - found.count, token: token, read: read), found: all))
    }

    /// The list with these photos as they are now. Each may be new, changed, hidden or gone.
    static func renew(_ all: [Photo], _ names: Set<String>) -> [Photo] {
        func now(_ predicate: NSPredicate) -> [Photo] {
            let options = options()
            options.predicate = predicate
            return photos(PHAsset.fetchAssets(with: options))
        }
        var new = now(NSPredicate(format: "localIdentifier IN %@", Array(names))), left = all.filter { !names.contains($0.id) }
        // Photos taken at the same moment stand in an order that only Photos knows, so all of that moment are asked for.
        let moments = Set(new.map(\.date)), shared = moments.filter { moment in contains(left, moment) || new.count { $0.date == moment } > 1 }
        if !shared.isEmpty {
            new = new.filter { !shared.contains($0.date) } + now(NSPredicate(format: "creationDate IN %@", shared.map { $0 as NSDate }))
            new.sort { $0.date < $1.date }
            left.removeAll { shared.contains($0.date) }
        }
        var merged: [Photo] = [], next = 0
        merged.reserveCapacity(left.count + new.count)
        for photo in left {
            while next < new.count, new[next].date < photo.date { merged.append(new[next]); next += 1 }
            merged.append(photo)
        }
        return merged + new[next...]
    }

    /// Whether one of these, which stand by date, was taken at this moment.
    private static func contains(_ photos: [Photo], _ moment: Date) -> Bool {
        var low = 0, high = photos.count
        while low < high { let middle = (low + high) / 2; if photos[middle].date < moment { low = middle + 1 } else { high = middle } }
        return low < photos.count && photos[low].date == moment
    }

    /// What files photos consist of, as Photos tells it without opening or downloading one. It says the
    /// type of the picture shown, so only RAWs and edited photos need a look at their list of files.
    @concurrent static func fileKinds(of assets: [String: PHAsset]) async -> [String: FileKind] {
        var kinds: [String: FileKind] = [:], raws: Set<String> = []
        let options = PHFetchOptions()
        options.includeAllBurstAssets = true
        if let album = PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: .smartAlbumRAW, options: nil).firstObject {
            PHAsset.fetchAssets(in: album, options: options).enumerateObjects { asset, _, _ in raws.insert(asset.localIdentifier) }
        }
        for (index, (id, asset)) in assets.enumerated() {
            if index % 500 == 0 {
                await Foreground.shared.waitForUse()
                guard !Task.isCancelled else { return kinds }
            }
            var types = [asset.contentType]
            if asset.mediaType == .video {
                kinds[id] = FileKind(video: FileKind.name(ofType: types[0].preferredFilenameExtension ?? types[0].identifier))
                continue
            }
            if raws.contains(id) || asset.hasAdjustments || types[0].conforms(to: .rawImage) {
                types = PHAssetResource.assetResources(for: asset).filter { $0.type == .photo || $0.type == .alternatePhoto }.map(\.contentType)
            }
            let still = types.first { !$0.conforms(to: .rawImage) }.map { FileKind.name(ofType: $0.preferredFilenameExtension ?? $0.identifier) }
            kinds[id] = FileKind(hasRaw: types.contains { $0.conforms(to: .rawImage) }, still: still)
        }
        return kinds
    }

    private static func collection(_ id: String) -> PHAssetCollection? {
        PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [id], options: nil).firstObject
    }

    static func photos(inAlbum id: String) -> [Photo] {
        guard let album = collection(id) else { return [] }
        let found = photos(PHAsset.fetchAssets(in: album, options: options()))
        // An album holds one shot of a burst. The others come from the library.
        let bursts = Set(found.compactMap(\.burst))
        guard !bursts.isEmpty else { return found }
        let present = Set(found.map(\.id))
        let others = bursts.flatMap { photos(PHAsset.fetchAssets(withBurstIdentifier: $0, options: options())) }.filter { !present.contains($0.id) }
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

    /// Counting takes several questions to Photos, so an album in which nothing changed is not counted again.
    private static func album(_ collection: PHAssetCollection, _ memory: LibraryMemory?) -> Album {
        // Only his own albums are known to say reliably that they changed.
        guard let memory, collection.assetCollectionType == .album, collection.assetCollectionSubtype == .albumRegular else { return count(collection) }
        let stamp = stamp(collection)
        if let known = memory.album(collection.localIdentifier, stamp) { return known }
        let settlings = memory.settlings, found = count(collection)
        memory.keep(found, stamp, since: settlings)
        return found
    }

    static func stamp(_ collection: PHAssetCollection) -> KeptLibrary.Stamp {
        KeptLibrary.Stamp(title: collection.localizedTitle, estimate: collection.estimatedAssetCount, start: collection.startDate, end: collection.endDate)
    }

    static func ownAlbums() -> PHFetchResult<PHAssetCollection> { PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: nil) }

    private static func count(_ collection: PHAssetCollection) -> Album {
        let assets = PHAsset.fetchAssets(in: collection, options: options()), count = assets.countOfAssets(with: .image) + assets.countOfAssets(with: .video)
        var cover: PHAsset?
        if count > 0 {
            // The cover he sees in Photos.
            if collection.assetCollectionType == .album { cover = PHAsset.fetchKeyAssets(in: collection, options: nil)?.firstObject }
            cover = cover ?? assets.lastObject
        }
        return Album(id: collection.localIdentifier, title: collection.localizedTitle ?? "Untitled", count: count,
                     cover: cover?.localIdentifier, canAdd: collection.canPerform(.addContent), end: collection.endDate ?? assets.lastObject?.creationDate)
    }

    /// Nil when the album is gone.
    static func count(ofAlbum id: String) -> Album? { collection(id).map(count) }

    private static func albums(_ type: PHAssetCollectionType, _ subtype: PHAssetCollectionSubtype) -> [PHAssetCollection] {
        var found: [PHAssetCollection] = []
        PHAssetCollection.fetchAssetCollections(with: type, subtype: subtype, options: nil).enumerateObjects { album, _, _ in found.append(album) }
        return found
    }

    /// Favorites, and his own albums and folders in the order of Photos, each folder with what lies in it.
    static func ownShelf(_ memory: LibraryMemory? = nil) -> Shelf { ownShelf { album($0, memory) } }

    private static func ownShelf(_ album: @escaping (PHAssetCollection) -> Album) -> Shelf {
        func open(_ children: PHFetchResult<PHCollection>, _ id: String, _ title: String) -> Shelf {
            var shelf = Shelf(id: id, title: title, entries: [])
            children.enumerateObjects { child, _, _ in
                if let collection = child as? PHAssetCollection {
                    shelf.entries.append(.album(album(collection)))
                } else if let folder = child as? PHCollectionList {
                    shelf.entries.append(.folder(open(PHCollection.fetchCollections(in: folder, options: nil), folder.localIdentifier, folder.localizedTitle ?? "Untitled")))
                }
            }
            return shelf
        }
        var shelf = open(PHCollection.fetchTopLevelUserCollections(with: nil), "own", "My Albums")
        // With access to selected photos only, Photos names the albums they are in, but not their order or folders.
        let known = Set(shelf.albums.map(\.id))
        shelf.entries += albums(.album, .albumRegular).filter { !known.contains($0.localIdentifier) }.map { .album(album($0)) }
        shelf.entries.insert(contentsOf: albums(.smartAlbum, .smartAlbumFavorites).map { .album(album($0)) }, at: 0)
        return shelf
    }

    /// The first of his own albums by their newest photos, without a look into the others. Hundreds take
    /// seconds to count, and Home shows about ten.
    static func firstAlbums(_ most: Int, _ memory: LibraryMemory) -> [Album] {
        memory.settle()
        var all: [PHAssetCollection] = []
        _ = ownShelf { all.append($0); return Album(id: $0.localIdentifier, title: "", count: 0, cover: nil, canAdd: false) }
        // One without a date, such as Favorites, has to be looked into to find its place.
        let dated = all.filter { $0.endDate != nil }.sorted { $0.endDate! > $1.endDate! }
        let undated = all.filter { $0.endDate == nil }.map { album($0, memory) }.filter { $0.count > 0 }
        let first = dated.lazy.map { album($0, memory) }.filter { $0.count > 0 }.prefix(most)
        return Array(newestFirst(undated + first).prefix(most))
    }

    /// Screenshots and screen recordings are left out, because the grid hides them.
    private static let mediaTypes: [(PHAssetCollectionSubtype, symbol: String)] = [
        (.smartAlbumVideos, "video"), (.smartAlbumSelfPortraits, "person.crop.square"), (.smartAlbumLivePhotos, "livephoto"), (.smartAlbumDepthEffect, "f.cursive.circle"),
        (.smartAlbumLongExposures, "plusminus.circle"), (.smartAlbumPanoramas, "pano"), (.smartAlbumTimelapses, "timelapse"), (.smartAlbumSlomoVideos, "slowmo"),
        (.smartAlbumCinematic, "video.badge.waveform"), (.smartAlbumBursts, "square.stack.3d.down.right"), (.smartAlbumSpatial, "pano.badge.play"), (.smartAlbumAnimated, "square.stack.3d.forward.dottedline"), (.smartAlbumRAW, "r.square.on.square"),
    ]

    /// Every album Photos lets an app see. There is no way to its People. Picks only ever go into his own,
    /// since what is added to a shared album is sent to others.
    static func shelves(_ memory: LibraryMemory? = nil) -> (own: Shelf, others: [Shelf], types: [Album]) {
        memory?.settle()
        func shelf(_ id: String, _ title: String, _ albums: [PHAssetCollection]) -> Shelf { Shelf(id: id, title: title, entries: albums.map { .album(album($0, memory)) }) }
        let own = ownShelf(memory)
        // A computer puts albums here by cable. They are in no list of his own.
        let synced = [PHAssetCollectionSubtype.albumSyncedAlbum, .albumSyncedEvent, .albumSyncedFaces, .albumImported].flatMap { albums(.album, $0) }
        return (own, [
            shelf("shared", "Shared Albums", albums(.album, .albumCloudShared)),
            shelf("synced", "From My Mac", synced),
        ], types())
    }

    /// The media types that hold something. All of them are counted in the time of ten albums, and Home shows them all.
    static func types() -> [Album] {
        mediaTypes.flatMap { type, symbol in
            albums(.smartAlbum, type).map { var found = count($0); found.symbol = symbol; return found }.filter { $0.count > 0 }
        }
    }

    /// How many of these photos are in an album. An album holds one shot of a burst and stands for all of
    /// them, so `bursts` names the burst of each photo that has one.
    static func count(of ids: [String], bursts: [String: String], inAlbum id: String) -> Int {
        guard let album = collection(id) else { return 0 }
        let options = options()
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
        /// Whether the picks follow each other in the album in the order they were added in.
        var isInOrder: Bool
    }

    /// Those of his own albums that photos can be added to, with the newest photos first.
    static func addable(_ shelf: Shelf) -> [Album] { newestFirst(shelf.albums.filter(\.canAdd)) }

    static func newestFirst(_ albums: [Album]) -> [Album] { albums.sorted { $0.end ?? .distantPast > $1.end ?? .distantPast } }

    /// The newest album of this name that photos can be added to.
    static func album(named title: String) -> Album? {
        addable(ownShelf()).first { $0.title.compare(title, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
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
    @concurrent static func canDelete(_ ids: [String]) async -> [String: Deletable] { await canDelete(PhotoAssets.fetch(ids)) }

    @concurrent static func canDelete(_ assets: [String: PHAsset]) async -> [String: Deletable] {
        let options = PHFetchOptions()
        options.includeAllBurstAssets = true
        options.includeHiddenAssets = true
        let isLimited = PHPhotoLibrary.authorizationStatus(for: .readWrite) == .limited
        return assets.mapValues { asset in
            var said = Deletable(isFree: asset.canPerform(.delete))
            guard asset.representsBurst, let burst = asset.burstIdentifier else { return said }
            PHAsset.fetchAssets(withBurstIdentifier: burst, options: options).enumerateObjects { other, _, _ in said.brings.insert(other.localIdentifier) }
            said.brings.remove(asset.localIdentifier)
            // With access to selected photos only, a burst may hold shots that the app does not see.
            if isLimited { said.brings.insert("unseen") }
            return said
        }
    }

    /// Those the library still has. One that was hidden meanwhile, as on another device, is not deleted, but iOS names it
    /// only where the Hidden album opens without Face ID.
    @concurrent static func remaining(_ ids: [String]) async -> Set<String> {
        let options = PHFetchOptions()
        options.includeAllBurstAssets = true
        options.includeHiddenAssets = true
        var found: Set<String> = []
        PHAsset.fetchAssets(withLocalIdentifiers: ids, options: options).enumerateObjects { asset, _, _ in found.insert(asset.localIdentifier) }
        return found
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

    /// The photos here that carry these iCloud names. For a name that is gone Photos answers with any other photo of
    /// the same content: after one of two copies was deleted, its No would go on to the one he kept. So only the same photo counts.
    static func localNames(of names: [String]) -> [String: String] {
        // Photos throws an exception that Swift cannot catch when a name is malformed.
        let names = names.filter { $0.wholeMatch(of: #/[0-9A-Fa-f-]{36}:\d+:[A-Za-z0-9+/=_-]+/#) != nil }.map(PHCloudIdentifier.init(stringValue:))
        let found = PHPhotoLibrary.shared().localIdentifierMappings(for: names)
        let here = Dictionary(found.compactMap { name, id in (try? id.get()).map { (name.stringValue, $0) } }) { first, _ in first }
        let own = cloudNames(of: Array(here.values))
        return here.filter { name, id in own[id]?.prefix(36) == name.prefix(36) }
    }

    private final class Placeholder: @unchecked Sendable { var id: String? }
}

/// Tells the app when the library changes underneath it.
final class LibraryObserver: NSObject, PHPhotoLibraryChangeObserver, Sendable {
    private let changed: @Sendable (PHChange) -> Void

    init(changed: @escaping @Sendable (PHChange) -> Void) {
        self.changed = changed
        super.init()
        PHPhotoLibrary.shared().register(self)
    }

    func photoLibraryDidChange(_ changeInstance: PHChange) { changed(changeInstance) }
}
