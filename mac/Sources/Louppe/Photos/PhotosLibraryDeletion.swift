import Foundation
import Photos
import os

/// What Photos says about deleting one item it still has.
struct PhotosDeletability: Equatable, Sendable {
    /// Photos lets no app delete shared and synced items.
    var isFree: Bool
    /// The other shots of this item's burst. Photos deletes a whole burst with its cover, and may do so
    /// with another shot.
    var brings: Set<String> = []
}

enum PhotosDeletionError: Error { case permissionDenied, changed }

/// Everything deleting asks of Photos. Tests put something else in its place: none may reach a real library.
protocol PhotosDeletionLibrary: Sendable {
    /// Fetched anew on every call. An item that isn't in the answer is no longer in the library.
    /// Throws without access, so that a lost permission never reads as deleted items.
    func deletability(of ids: [String], cancellation: CancelFlag) async throws -> [String: PhotosDeletability]
    /// One change with exactly the plan's items, or none (`PhotosDeletionError.changed`) if the plan no longer
    /// holds. macOS asks first, and a refusal throws `PHPhotosError.userCancelled`.
    func delete(_ plan: PhotosDeletionPlan) async throws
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
    let noCount: Int
    /// Items that Photos can't delete, or no longer has.
    let lockedCount: Int
    /// Shots of bursts that don't go as a whole. They stay, or a shot nobody chose could go with them.
    let burstCount: Int

    init(mode: CleanUpMode, candidates: [Candidate], deletability: [String: PhotosDeletability]) {
        self.mode = mode
        self.candidates = candidates
        var ids = Set(candidates.lazy.map(\.assetID).filter { deletability[$0]?.isFree == true })
        lockedCount = candidates.count - ids.count
        let shots = ids.filter { deletability[$0]?.brings.isEmpty == false }
        // A shot that stays can be one that others counted on, so go on until nothing changes.
        while true {
            let kept = shots.filter { ids.contains($0) && !deletability[$0]!.brings.isSubset(of: ids) }
            guard !kept.isEmpty else { break }
            ids.subtract(kept)
        }
        burstCount = candidates.count - lockedCount - ids.count
        assetIDs = ids
        noCount = candidates.count { $0.rating == .no && ids.contains($0.assetID) }
    }
}

/// The one place where Louppe deletes from Photos. It never prompts for access.
actor NativePhotosDeletionLibrary: PhotosDeletionLibrary {
    static let shared = NativePhotosDeletionLibrary()

    func deletability(of ids: [String], cancellation: CancelFlag) throws -> [String: PhotosDeletability] {
        try Self.deletability(of: ids, cancellation: cancellation)
    }

    func delete(_ plan: PhotosDeletionPlan) async throws {
        _ = try Self.authorization()
        let refused = OSAllocatedUnfairLock(initialState: false)
        // `@Sendable`: PhotoKit runs this on its own queue, not on this actor.
        try await PHPhotoLibrary.shared().performChanges { @Sendable in
            // Once more, bursts included, because PhotoKit may have queued the change behind another.
            let assets = Self.assets(Array(plan.assetIDs))
            guard Set(assets.map(\.localIdentifier)) == plan.assetIDs,
                  let says = try? Self.deletability(of: plan.candidates.map(\.assetID), cancellation: CancelFlag()),
                  PhotosDeletionPlan(mode: plan.mode, candidates: plan.candidates, deletability: says) == plan else {
                refused.withLock { $0 = true }
                return
            }
            PHAssetChangeRequest.deleteAssets(assets as NSArray)
        }
        if refused.withLock({ $0 }) { throw PhotosDeletionError.changed }
    }

    private static func deletability(of ids: [String], cancellation: CancelFlag) throws -> [String: PhotosDeletability] {
        let isLimited = try authorization() == .limited
        var answer: [String: PhotosDeletability] = [:]
        answer.reserveCapacity(ids.count)
        for start in stride(from: 0, to: ids.count, by: 1_000) {
            if cancellation.isSet { throw CancellationError() }
            autoreleasepool {
                for asset in assets(Array(ids[start..<min(ids.count, start + 1_000)])) {
                    var said = PhotosDeletability(isFree: asset.canPerform(.delete))
                    if let burst = asset.burstIdentifier {
                        PHAsset.fetchAssets(withBurstIdentifier: burst, options: options()).enumerateObjects { shot, _, _ in
                            said.brings.insert(shot.localIdentifier)
                        }
                        // A burst that doesn't list this shot, or access to chosen items only: there may be
                        // shots that Louppe can't see, so this one stays.
                        if said.brings.remove(asset.localIdentifier) == nil || isLimited { said.brings.insert("unseen") }
                    }
                    answer[asset.localIdentifier] = said
                }
            }
        }
        // Access lost on the way would leave items out of the answer.
        _ = try authorization()
        return answer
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
