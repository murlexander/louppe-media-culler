import Foundation

/// Clean Up on a camera. A camera has no Trash, so all files of a photo go to the Mac's Trash as
/// copies before the first of them is deleted on the camera.
enum CameraCleanUp {
    /// Ends at the first problem: a camera that fails once rarely gets better, and a photo left on it is safe.
    static func run(_ photos: [CleanUpPhotoSnapshot], in folder: CameraFolder, staging: URL, trash: @Sendable (URL) throws -> URL,
                    isStopped: () -> Bool, progress: @escaping CleanUpWorker.Progress) -> TrashBatchResult {
        var reporter = ThrottledProgress(total: photos.reduce(0) { $0 + $1.item.individualFiles.count }, callback: progress)
        var removed: [TrashedPhotoSnapshot] = [], problem: String?, leftPart = false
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
                try folder.requireDeletable(files)
                let copies = try files.map { TrashedFile(original: $0, trash: try copyToTrash($0, in: folder, staging: staging, trash: trash)) }
                try requireSamePhoto()
                let partners = try folder.partners(of: files).map { (url: $0, copy: try copy($0, in: folder, to: staging.appendingPathComponent("Partners"))) }
                let outcome = Result { try folder.delete(files) }
                for partner in partners {
                    if !folder.stillHolds(partner.url, copiedTo: partner.copy) {
                        _ = try trash(partner.copy)
                        problem = CameraError.partnerGone(partner.url.lastPathComponent).localizedDescription
                        leftPart = true
                    } else { try? FileManager.default.removeItem(at: partner.copy) }
                }
                try outcome.get()
                removed.append(TrashedPhotoSnapshot(index: photo.index, item: photo.item, files: copies))
                reporter.advance(by: files.count)
            } catch {
                leftPart = leftPart || files.contains { folder.size(of: $0) == nil }
                problem = problem ?? error.localizedDescription
            }
        }
        reporter.finish()
        try? FileManager.default.removeItem(at: staging)
        return TrashBatchResult(succeeded: removed, stalePhotos: [], failedPhotos: problem == nil ? 0 : photos.count - removed.count,
                                inconsistentPhotos: 0, journalFailure: false, requiresRecovery: false,
                                cameraProblem: problem, leftPartOfAPhoto: leftPart)
    }

    private static func copyToTrash(_ url: URL, in folder: CameraFolder, staging: URL, trash: (URL) throws -> URL) throws -> URL {
        let landed = try trash(try copy(url, in: folder, to: staging))
        try requireWhole(landed, of: url, in: folder)
        return landed
    }

    private static func copy(_ url: URL, in folder: CameraFolder, to place: URL) throws -> URL {
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let copy = place.appendingPathComponent(url.lastPathComponent)
        try? FileManager.default.removeItem(at: copy)
        try folder.save(url, to: copy)
        try requireWhole(copy, of: url, in: folder)
        return copy
    }

    private static func requireWhole(_ copy: URL, of url: URL, in folder: CameraFolder) throws {
        guard let size = folder.size(of: url), try copy.resourceValues(forKeys: [.fileSizeKey]).fileSize.map(Int64.init) == size else {
            throw CameraError.incomplete
        }
    }

    @Sendable static func trash(_ url: URL) throws -> URL {
        var landed: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &landed)
        guard let landed = landed as URL? else { throw CameraError.incomplete }
        return landed
    }
}
