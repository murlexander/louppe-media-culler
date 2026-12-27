import Foundation

/// Clean Up on a camera. A camera has no Trash, so all files of a photo go to the Mac's Trash as
/// copies before the first of them is deleted on the camera.
enum CameraCleanUp {
    /// Leaves out what the camera won't delete, unless that happens three times after the copy was made. Ends
    /// at any other problem: a camera that fails once rarely gets better, and a photo left on it is safe.
    static func run(_ photos: [CleanUpPhotoSnapshot], in folder: CameraFolder, staging: URL, trash: @Sendable (URL) throws -> URL,
                    isStopped: () -> Bool, progress: @escaping CleanUpWorker.Progress) -> TrashBatchResult {
        var reporter = ThrottledProgress(total: photos.reduce(0) { $0 + $1.item.individualFiles.count }, callback: progress)
        var removed: [TrashedPhotoSnapshot] = [], problem: String?, refusal: String?, refused = 0, refusedDeletes = 0, leftPart = false, keepsStaging = false
        // Its own place: what an earlier run had to leave there stays.
        let all = staging, staging = all.appendingPathComponent(UUID().uuidString, isDirectory: true)
        // A JPEG goes after the RAW it belongs to, also when they are listed as two photos.
        let photos = photos.enumerated().sorted {
            (folder.hasCompanions($0.element.item.individualFiles.map(\.url)) ? 1 : 0, $0.offset)
                < (folder.hasCompanions($1.element.item.individualFiles.map(\.url)) ? 1 : 0, $1.offset)
        }.map(\.element)
        for photo in photos where problem == nil && !isStopped() {
            let files = photo.item.individualFiles.map(\.url)
            // Another card may hold another photo of the same name.
            func requireSamePhoto() throws {
                guard photo.validationFiles.allSatisfy({ $0.scannedIdentity != nil && MediaSourceRevision(url: $0.url, identity: $0.scannedIdentity).matchesCurrentFile() })
                else { throw CameraError.changed(photo.item.displayName) }
            }
            do {
                try requireSamePhoto()
                do { try folder.requireDeletable(files) } catch let error as CameraError {
                    guard error.isAboutOnePhoto else { throw error }
                    refusal = refusal ?? error.localizedDescription
                    refused += 1
                    reporter.advance(by: files.count)
                    continue
                }
                let copies = try files.map { try copyToTrash($0, in: folder, staging: staging, trash: trash) }
                let partners = folder.partners(of: files)
                let kept = try partners.map { try copy($0.url, in: folder, to: staging) }
                try requireSamePhoto()
                // A card can be changed without a word from the camera.
                for (file, copy) in zip(files, copies) where try !folder.begins(file, with: copy.head) { throw CameraError.changed(photo.item.displayName) }
                try settle(staging)
                let outcome = Result { try folder.delete(files) }
                for (partner, copy) in zip(partners, kept) {
                    if (try? folder.begins(partner.url, with: copy.head, downloading: true)) == true {
                        try? FileManager.default.removeItem(at: copy.url)
                        continue
                    }
                    leftPart = true
                    do {
                        _ = try trash(copy.url)
                        problem = CameraError.partnerGone(partner.url.lastPathComponent).localizedDescription
                    } catch {
                        // The next launch tries again.
                        keepsStaging = true
                        problem = error.localizedDescription
                    }
                }
                try outcome.get()
                if !leftPart { folder.trust(partners) }
                removed.append(TrashedPhotoSnapshot(index: photo.index, item: photo.item, files: zip(files, copies).map { TrashedFile(original: $0, trash: $1.url) }))
                reporter.advance(by: files.count)
            } catch {
                let isWhole = files.allSatisfy { folder.size(of: $0) != nil }
                if case CameraError.undeleted = error, isWhole, problem == nil, refusedDeletes < 2 {
                    // Said before a protected photo: this one also has a copy in the Trash.
                    if refusedDeletes == 0 { refusal = error.localizedDescription }
                    refusedDeletes += 1
                    refused += 1
                    reporter.advance(by: files.count)
                    continue
                }
                leftPart = leftPart || !isWhole
                problem = problem ?? error.localizedDescription
            }
        }
        reporter.finish()
        if !keepsStaging { try? FileManager.default.removeItem(at: staging) }
        rmdir(all.path)
        return TrashBatchResult(succeeded: removed, stalePhotos: [], failedPhotos: problem == nil ? refused : photos.count - removed.count,
                                inconsistentPhotos: 0, journalFailure: false, requiresRecovery: false,
                                cameraProblem: problem ?? refusal, leftPartOfAPhoto: leftPart,
                                wasStopped: problem == nil && removed.count + refused < photos.count)
    }

    private typealias Copy = (url: URL, head: Data)

    private static func copyToTrash(_ url: URL, in folder: CameraFolder, staging: URL, trash: (URL) throws -> URL) throws -> Copy {
        let copy = try copy(url, in: folder, to: staging), landed = try trash(copy.url)
        try requireWhole(landed, of: url, in: folder)
        return (landed, copy.head)
    }

    /// The copies must be in their places on the disk before the camera forgets the photo.
    private static func settle(_ staging: URL) throws {
        let descriptor = open(staging.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(descriptor) }
        guard fcntl(descriptor, F_FULLFSYNC) == 0 || fsync(descriptor) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    /// Hidden until it is whole, so that nothing takes a part of it for the photo.
    private static func copy(_ url: URL, in folder: CameraFolder, to staging: URL) throws -> Copy {
        let place = staging.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let arriving = place.appendingPathComponent(".arriving"), copy = place.appendingPathComponent(url.lastPathComponent)
        folder.forgetWhole(url)
        try folder.save(url, to: arriving)
        try requireWhole(arriving, of: url, in: folder)
        try FileManager.default.moveItem(at: arriving, to: copy)
        return (copy, try CameraFolder.head(of: copy))
    }

    private static func requireWhole(_ copy: URL, of url: URL, in folder: CameraFolder) throws {
        guard let size = folder.size(of: url), try copy.resourceValues(forKeys: [.fileSizeKey]).fileSize.map(Int64.init) == size else {
            throw CameraError.incomplete
        }
    }
}
