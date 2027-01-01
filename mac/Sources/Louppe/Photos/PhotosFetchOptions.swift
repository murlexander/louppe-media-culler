import Photos

/// Albums and the delete check both fetch with these options. The delete check
/// finds the other shots of a burst this way: seeing fewer items, it could let
/// a delete take photos it never named.
extension PHFetchOptions {
    /// Hidden photos, every shot of a burst, and shared or synced items too.
    static func everyAsset() -> PHFetchOptions {
        let options = PHFetchOptions()
        options.includeHiddenAssets = true
        options.includeAllBurstAssets = true
        options.includeAssetSourceTypes = [.typeUserLibrary, .typeCloudShared, .typeiTunesSynced]
        return options
    }
}
