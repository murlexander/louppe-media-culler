import Foundation
import Photos
import os

/// What Photos says about deleting one item it still has.
struct PhotosDeletability: Equatable, Sendable {
    /// Photos lets no app delete shared and synced items.
    var isFree: Bool
    /// The other shots of the burst this item is the cover of. Deleting a cover deletes the whole burst;
    /// deleting another shot of it deletes only that one.
    var brings: Set<String> = []
}

enum PhotosDeletionError: Error { case permissionDenied, changed }

/// Everything deleting asks of Photos. Tests put something else in its place: none may reach a real library.
protocol PhotosDeletionLibrary: Sendable {
    /// Fetched anew on every call. An item that isn't in the answer is no longer in the library.
    /// Throws without access, so that a lost permission never reads as deleted items.
    func deletability(of ids: [String], cancellation: CancelFlag) async throws -> [String: PhotosDeletability]
    /// One change with exactly these items, or none (`PhotosDeletionError.changed`). macOS asks first, and a
    /// refusal throws `PHPhotosError.userCancelled`.
    func delete(_ ids: [String]) async throws
}

/// What one Clean Up choice takes from Photos. The confirmation shows it, and right before the request it is
/// made again: anything that differs stops the deletion.
struct PhotosDeletionPlan: Equatable, Sendable {
    struct Candidate: Equatable, Sendable {
        let assetID: String
        let rating: Rating
    }

    let mode: CleanUpMode
    /// Everything the choice and its scope mean, left-out items included.
    let candidates: [Candidate]
    let assetIDs: Set<String>
    /// What Photos is asked for: of a burst that goes as a whole only the cover, so that macOS names no other shots.
    let requestIDs: [String]
    let noCount: Int
    /// Items that Photos can't delete, or no longer has.
    let lockedCount: Int
    /// Covers of bursts with a shot that isn't among these items. They stay, or that shot would go unseen.
    let coverCount: Int

    init(mode: CleanUpMode, candidates: [Candidate], deletability: [String: PhotosDeletability]) {
        self.mode = mode
        self.candidates = candidates
        var ids = Set(candidates.lazy.map(\.assetID).filter { deletability[$0]?.isFree == true })
        lockedCount = candidates.count - ids.count
        let covers = ids.filter { deletability[$0]?.brings.isEmpty == false }.sorted()
        // A cover that stays can be one that another burst counted on, so go on until nothing changes.
        while true {
            let kept = covers.filter { ids.contains($0) && !deletability[$0]!.brings.isSubset(of: ids) }
            guard !kept.isEmpty else { break }
            ids.subtract(kept)
        }
        coverCount = candidates.count - lockedCount - ids.count
        var brought: Set<String> = []
        for cover in covers where ids.contains(cover) && !brought.contains(cover) {
            brought.formUnion(deletability[cover]!.brings)
        }
        assetIDs = ids
        requestIDs = candidates.map(\.assetID).filter { ids.contains($0) && !brought.contains($0) }
        noCount = candidates.count { $0.rating == .no && ids.contains($0.assetID) }
    }
}

/// The one place where Louppe deletes from Photos. It never prompts for access.
actor NativePhotosDeletionLibrary: PhotosDeletionLibrary {
    static let shared = NativePhotosDeletionLibrary()

    func deletability(of ids: [String], cancellation: CancelFlag) throws -> [String: PhotosDeletability] {
        let isLimited = try Self.authorization() == .limited
        var answer: [String: PhotosDeletability] = [:]
        answer.reserveCapacity(ids.count)
        for start in stride(from: 0, to: ids.count, by: 1_000) {
            if cancellation.isSet { throw CancellationError() }
            autoreleasepool {
                for asset in Self.assets(Array(ids[start..<min(ids.count, start + 1_000)])) {
                    var said = PhotosDeletability(isFree: asset.canPerform(.delete))
                    if asset.representsBurst, let burst = asset.burstIdentifier {
                        PHAsset.fetchAssets(withBurstIdentifier: burst, options: Self.options()).enumerateObjects { shot, _, _ in
                            said.brings.insert(shot.localIdentifier)
                        }
                        // A burst that doesn't list its own cover, or access to chosen items only: there may be
                        // shots that Louppe can't see, so the cover stays.
                        if said.brings.remove(asset.localIdentifier) == nil || isLimited { said.brings.insert("unseen") }
                    }
                    answer[asset.localIdentifier] = said
                }
            }
        }
        // Access lost on the way would leave items out of the answer.
        _ = try Self.authorization()
        return answer
    }

    func delete(_ ids: [String]) async throws {
        _ = try Self.authorization()
        let refused = OSAllocatedUnfairLock(initialState: false)
        // `@Sendable`: PhotoKit runs this on its own queue, not on this actor.
        try await PHPhotoLibrary.shared().performChanges { @Sendable in
            // Once more, because PhotoKit may have queued the change behind another.
            let assets = Self.assets(ids)
            guard Set(assets.map(\.localIdentifier)) == Set(ids), assets.allSatisfy({ $0.canPerform(.delete) }) else {
                refused.withLock { $0 = true }
                return
            }
            PHAssetChangeRequest.deleteAssets(assets as NSArray)
        }
        if refused.withLock({ $0 }) { throw PhotosDeletionError.changed }
    }

    private static func authorization() throws -> PHAuthorizationStatus {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard status == .authorized || status == .limited else { throw PhotosDeletionError.permissionDenied }
        return status
    }

    private static func assets(_ ids: [String]) -> [PHAsset] {
        var assets: [PHAsset] = []
        PHAsset.fetchAssets(withLocalIdentifiers: ids, options: options()).enumerateObjects { asset, _, _ in assets.append(asset) }
        return assets
    }

    private static func options() -> PHFetchOptions {
        let options = PHFetchOptions()
        options.includeHiddenAssets = true
        options.includeAllBurstAssets = true
        options.includeAssetSourceTypes = [.typeUserLibrary, .typeCloudShared, .typeiTunesSynced]
        return options
    }
}
