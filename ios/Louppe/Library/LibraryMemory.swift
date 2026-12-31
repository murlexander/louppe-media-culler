import Photos

/// What Photos has noted down since a moment: the names of the photos and albums that came, went or changed.
struct LibraryHistory: Sendable {
    /// Where the history stood when it was asked.
    let token: Data
    var photos: Set<String> = [], albums: Set<String> = []
    /// Those of the photos that came in. One that was hidden and is shown again is not among them.
    var new: Set<String> = []

    /// With more than this, or a history that takes longer to tell, reading everything is as quick.
    static let most = 2000, longest = Duration.milliseconds(300)

    static var now: Data { (try? NSKeyedArchiver.archivedData(withRootObject: PHPhotoLibrary.shared().currentChangeToken, requiringSecureCoding: true)) ?? Data() }

    /// Nil when Photos cannot tell, or tells too much. Its history does not go back forever, and there is none
    /// with access to selected photos only: another selection is no change to it.
    static func since(_ token: Data) -> LibraryHistory? {
        guard PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized,
              let start = try? NSKeyedUnarchiver.unarchivedObject(ofClass: PHPersistentChangeToken.self, from: token) else { return nil }
        // What comes in while this reads is in the next history too. Nothing falls between two of them.
        var history = LibraryHistory(token: now)
        let end = ContinuousClock.now + longest
        do {
            for change in try PHPhotoLibrary.shared().fetchPersistentChanges(since: start) {
                let photos = try change.changeDetails(for: .asset), albums = try change.changeDetails(for: .assetCollection)
                history.photos.formUnion(photos.insertedLocalIdentifiers.union(photos.updatedLocalIdentifiers).union(photos.deletedLocalIdentifiers))
                history.new.formUnion(photos.insertedLocalIdentifiers)
                history.albums.formUnion(albums.insertedLocalIdentifiers.union(albums.updatedLocalIdentifiers).union(albums.deletedLocalIdentifiers))
                if history.photos.count > most || ContinuousClock.now > end { return nil }
            }
        } catch { return nil }
        return history
    }
}

/// What was read from Photos, now or on another day, and Photos' word on what of it is still true. Only what
/// changed since is read again.
final class LibraryMemory: @unchecked Sendable {
    /// All photos, as they were after so many changes.
    /// `hasMoved` when a photo was hidden, shown again or deleted since the look before, or when nobody can tell.
    struct Look: @unchecked Sendable { let changes: Int; let photos: KeptLibrary.Photos; let found: PHFetchResult<PHAsset>; var isNew = true, hasMoved = true }

    private let file: URL
    private let lock = NSLock()
    /// Held while the file is read or written, which the main thread never waits for.
    private let door = NSLock()
    private var isOpen = false, isWritten = true
    private var count = 0
    private var all: KeptLibrary.Photos?
    private var isCurrent = false
    private var albums: KeptLibrary.Albums?
    /// Photos speaks up about changes to what an app has fetched, so the last answers are kept.
    private var found: PHFetchResult<PHAsset>?, foundAlbums: PHFetchResult<PHAssetCollection>?
    /// Photos came, went or changed since the albums were last compared.
    private var isEarly = false
    /// How often albums were let go. One that was being counted meanwhile is not kept.
    private var settled = 0

    init(file: URL = KeptLibrary.standard) { self.file = file }

    /// How many changes there were. What was being read during one may be old, and is not kept.
    var changes: Int { lock.withLock { count } }
    /// No photo came, went or changed since they were all read.
    var hasAllPhotos: Bool { lock.withLock { isCurrent } }
    /// The same for albums.
    var settlings: Int { lock.withLock { settled } }

    private func open() {
        door.withLock {
            guard !isOpen, PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized else { return }
            isOpen = true
            // The first question of a process waits 0.2 s for Photos to open its library, and need not wait for the file too.
            DispatchQueue.global(qos: .userInitiated).async { _ = PHPhotoLibrary.shared().currentChangeToken }
            guard let kept = KeptLibrary.read(file) else { return }
            lock.withLock { if all == nil { all = kept.photos }; if albums == nil { albums = kept.albums } }
        }
    }

    // MARK: Photos

    /// All photos as they are now, if they were read before and Photos can say what changed since. The list has to
    /// agree with Photos in number, first and last photo as well.
    func look() -> Look? {
        open()
        let (known, changes) = lock.withLock { (all, count) }
        guard var known, let history = LibraryHistory.since(known.token) else { return nil }
        let found = PhotoLibrary.everything()
        var hasMoved = false
        if !history.photos.isEmpty {
            func names() -> Set<String> { Set(known.all.lazy.map(\.id).filter(history.photos.contains)) }
            let before = names()
            known.all = PhotoLibrary.renew(known.all, history.photos)
            let now = names()
            hasMoved = !before.isSubset(of: now) || !now.subtracting(before).isSubset(of: history.new)
        }
        known.token = history.token
        guard known.all.count + known.others == found.count, known.others > 0 || known.all.first?.id == found.firstObject?.localIdentifier && known.all.last?.id == found.lastObject?.localIdentifier else { return nil }
        return Look(changes: changes, photos: known, found: found, isNew: !history.photos.isEmpty, hasMoved: hasMoved)
    }

    func keep(_ look: Look) {
        lock.withLock {
            if look.isNew { isWritten = false }
            (all, found) = (look.photos, look.found)
            isCurrent = look.changes == count
            // Photos goes on giving the old number for an album after a photo in it was hidden or shown again, and its
            // history does not name the album.
            if look.hasMoved, let known = albums?.known.keys { albums!.unsure.formUnion(known); isWritten = false }
        }
    }

    // MARK: Albums

    /// Before the albums are read. Lets go of those that something happened to since they were counted.
    func settle() {
        open()
        guard let known = lock.withLock({ albums }) else {
            let now = LibraryHistory.now, foundAlbums = PhotoLibrary.ownAlbums()
            return lock.withLock {
                self.foundAlbums = foundAlbums
                if albums == nil { albums = KeptLibrary.Albums(token: now) }
            }
        }
        let history = LibraryHistory.since(known.token), now = history?.token ?? LibraryHistory.now, foundAlbums = PhotoLibrary.ownAlbums()
        lock.withLock {
            self.foundAlbums = foundAlbums
            guard albums?.token == known.token else { return }
            albums!.token = now
            if let history, history.photos.isEmpty, history.albums.isEmpty { return }
            settled += 1
            isWritten = false
            if history?.photos.isEmpty != true { isEarly = true }
            // One new album or name moves the places of all others, and Photos calls each of them changed. Then, and when it can't
            // say what changed, those that look the same stay for now, or they would take seconds to appear. `save` counts them.
            let areUnsure = history.map { $0.albums.count > 20 } ?? true
            albums!.known = albums!.known.filter { id, one in
                guard let history else { return true }
                return (areUnsure || !history.albums.contains(id)) && one.album.cover.map(history.photos.contains) != true
            }
            if areUnsure { albums!.unsure.formUnion(history?.albums ?? Set(albums!.known.keys)) }
            albums!.unsure.formIntersection(albums!.known.keys)
        }
    }

    func album(_ id: String, _ stamp: KeptLibrary.Stamp) -> PhotoLibrary.Album? {
        lock.withLock { albums?.known[id].flatMap { $0.stamp == stamp ? $0.album : nil } }
    }

    func keep(_ album: PhotoLibrary.Album, _ stamp: KeptLibrary.Stamp, since settlings: Int) {
        lock.withLock {
            guard settlings == settled, albums != nil else { return }
            albums!.known[album.id] = KeptLibrary.Known(album: album, stamp: stamp)
            isWritten = false
        }
    }

    // MARK: On the disk

    /// After each look, last of all. Writes what is new. Once a day everything is also read from Photos itself and
    /// compared, because no one promises that its history is complete. False when they differ: what was kept is
    /// gone then, and the next look reads everything.
    @concurrent func save() async -> Bool {
        await Foreground.shared.waitForUse()
        let day = 86_400.0, read = lock.withLock { all?.read }
        if let read, abs(read.timeIntervalSinceNow) > day, await !isTrue() {
            lock.withLock { settled += 1; (all, found, albums, isCurrent) = (nil, nil, nil, false) }
            return false
        }
        guard await areSettled() else { return false }
        let unsure = lock.withLock { albums?.unsure ?? [] }, areTrue = await areTrue(unsure)
        door.withLock {
            guard PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized, PHPhotoLibrary.shared().unavailabilityReason == nil else { return }
            let kept = lock.withLock { () -> KeptLibrary? in
                guard !isWritten, all != nil else { return nil }
                isWritten = true
                return KeptLibrary(photos: all, albums: albums)
            }
            guard let kept else { return }
            // Without the file the next start reads everything, as the first one did.
            do { try kept.write(to: file) } catch { KeptLibrary.delete(file); lock.withLock { isWritten = false } }
        }
        return areTrue
    }

    /// Photos brings the number it keeps for an album up to date a moment after the photos in it. An album looked at
    /// in between seems unchanged, so after a change all are compared once more. False when one was looked at too early.
    private func areSettled() async -> Bool {
        guard lock.withLock({ isEarly }) else { return true }
        try? await Task.sleep(for: .seconds(1))
        await Foreground.shared.waitForUse()
        lock.withLock { isEarly = false }
        var areSettled = true
        PhotoLibrary.ownAlbums().enumerateObjects { [self] album, _, _ in
            let stamp = PhotoLibrary.stamp(album)
            if let known = lock.withLock({ albums?.known[album.localIdentifier] }), known.stamp != stamp { areSettled = false }
        }
        return areSettled
    }

    /// Counts these albums again. One with another count than before is let go of.
    private func areTrue(_ ids: Set<String>) async -> Bool {
        var areTrue = true
        for id in ids {
            await Foreground.shared.waitForUse()
            let (known, settlings) = lock.withLock { (albums?.known[id], settled) }
            guard let known else { continue }
            let now = PhotoLibrary.count(ofAlbum: id)
            lock.withLock {
                isWritten = false
                // Something changed meanwhile, and the look that follows asks once more.
                guard settlings == settled else { albums?.unsure.insert(id); return }
                if now == known.album { albums?.unsure.remove(id) } else { albums?.known[id] = nil; areTrue = false }
            }
        }
        return areTrue
    }

    private func isTrue() async -> Bool {
        let token = LibraryHistory.now, now = Date.now, fresh = PhotoLibrary.allPhotos()
        // What came in meanwhile is in one of them, and is brought into the other.
        guard let history = LibraryHistory.since(token), let kept = look(), PhotoLibrary.renew(fresh, history.photos) == kept.photos.all else { return false }
        settle()
        guard await areTrue(lock.withLock { Set(albums?.known.keys.map { $0 } ?? []) }) else { return false }
        lock.withLock { all?.read = now; isWritten = false }
        return true
    }

    // MARK: Changes

    func take(_ change: PHChange) {
        // With access to selected photos only, a change may be another selection.
        if PHPhotoLibrary.authorizationStatus(for: .readWrite) == .limited { return forget() }
        let (known, found) = lock.withLock { () -> (Data?, PHFetchResult<PHAsset>?) in
            count += 1
            return (isCurrent ? all?.token : nil, found)
        }
        // Not under the lock: the main thread asks too.
        guard let known else { return }
        // The history may not have caught up with the change yet, so what came or went counts as well.
        let details = found.flatMap { change.changeDetails(for: $0) }
        let isOther = details.map { !$0.hasIncrementalChanges || $0.insertedIndexes?.isEmpty == false || $0.removedIndexes?.isEmpty == false } ?? false
        guard isOther || LibraryHistory.since(known)?.photos.isEmpty != true else { return }
        // What was read after the change began to count is new already.
        lock.withLock { if all?.token == known { isCurrent = false } }
    }

    /// With other access there may be other photos in everything. Only full access leaves something on the disk.
    func forget() {
        lock.withLock { count += 1; settled += 1; (all, found, foundAlbums, albums, isCurrent, isWritten) = (nil, nil, nil, nil, false, true) }
        let access = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard access != .authorized, access != .notDetermined else { return }
        Task.detached(priority: .utility) { [self] in door.withLock { KeptLibrary.delete(file); isOpen = false } }
    }
}
