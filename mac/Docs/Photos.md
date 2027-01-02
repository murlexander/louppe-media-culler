# Apple Photos

Reviewing, exporting, adding to an album and cleaning up items of the Photos library.
Read this before changing `Sources/Louppe/Photos/`.

| Subject | Type |
| --- | --- |
| Queries and the open selection | `PhotosLibraryService`, `PhotosReviewBatch` |
| Pictures, originals, downloads | `PhotosMediaSession`, `PhotosMediaProvider`, `PhotosResourceTransfer` |
| The iCloud permission | `PhotosDownloadPermission` |
| Marks | `PhotosReviewDecisions` |
| Export | `PhotosCopyWorker` |
| Add to Album | `PhotosLibraryOrganizationService` |
| Clean Up | `SessionStore+PhotosDeletion`, `PhotosDeletionPlan`, `NativePhotosDeletionLibrary` |

## Never touch the library by accident

- Only Add to Album and Clean Up change the library, each after a confirmation. Review,
  marks and Export request no change. Never touch files inside the library package.
- No test, capture or probe may reach a real library. Use `MockPhotosDeletion` and the
  mocked clients.
- Finder Trash, Move, Rename, Organize and XMP are refused for a Photos review in the
  central capabilities and again when they run.
- The item URLs are made-up keys for caches. They never prove that a file exists.

## Opening and reading

- Opening reads the list, dates and marks, and no picture or original. Refuse an
  incomplete list. Keep the fetch result and look assets up by ID; don't hold every
  `PHAsset`.
- Exif, file size and quality cues are in the original. Leave out their rows, filters
  and sorts, and never show them as unavailable. Names and types of originals are
  unknown until one is read.
- Requests use `.unadjusted` and `.aspectFit`. PhotoKit may call back before it
  returns the request ID, and a cancelled request may never call back.
- A preview is never called 100% detail. Small local pictures (`isFallback`) say so or
  offer a download, so they can't pass for a blurry photo.
- An original loads only for a zoom, a video or Export, one at a time, within 5 GB of
  staging. A lease keeps the file until its user is done. Live Photos use the still,
  RAW+JPEG the primary original.
- `.original` image requests are not an exact file. Export takes the primary `.photo`
  or `.video` resource.
- Pictures belong to this review and revision, not to the asset ID alone. A late
  callback can't reach a closed review. Waiting for a header read never blocks the media
  actor or the main actor, and a cancelled one ends before its file and lane are
  released.

## The iCloud permission

- `PhotosDownloadPermission` covers pictures and originals. Never asked means off. A
  yes to only one of the two switches from before 1.16 asks again.
- Without it nothing is downloaded. Read it again when a queued request starts. The
  chooser's switch is stored by **Open**, never by Cancel. Giving the permission loads
  only what failed for lack of it, in the open item and the visible tiles.
- Taking it back stops downloads for Gallery and tiles. A file that Export is copying
  finishes.
- `PhotosLibraryClient.access()` must not prompt.
- The requested size limits pixels, not bytes from iCloud. Don't promise small
  downloads.

## Marks

- Marks live in Application Support, keyed by asset ID and never by the identity or
  fingerprint of a cached file, with the same saving, Retry and Quit rules as a folder.
  Each save merges with the file on disk under a lock and refuses a damaged or unknown
  format.
- Marks of deleted items stay, so a recovered item gets them back.

## Export

- Copy only, to one destination, one original at a time through the journaled
  `ExportWorker`. Never stage the whole export, and never export a preview or the
  edited picture.
- Finished copies stay after a later failure. Check free space again for each original.

## Add to Album

- It only adds the confirmed items to an album, or makes a new album. It never removes,
  edits or sets Favorites.
- Batches hold at most 200 items. Fetch IDs and rights again inside the change, and
  verify the result after each.
- Never repeat an uncertain creation by its title. Report what is verified, missing and
  unprocessed.
- PhotoKit owns these changes. The file journal makes no claim about them.
  `activeFileOperation` is held until the check ends.

## Clean Up

- `NativePhotosDeletionLibrary` is the only code that calls `deleteAssets`.
- Show the plan, save marks, build the plan again from a fresh fetch, and send one
  request only if it and the live marks equal what was confirmed. The change block
  builds it once more and refuses everything if anything differs.
- macOS then asks its own question. A No there changes nothing and reports nothing.
- Deleting a burst's cover deletes its unseen shots. Leave out every shot of a burst
  unless all are named, and all of them with limited access.
- The confirmation always says who can recover an item, because PhotoKit doesn't tell
  who added it to a Shared Library.
- Deleted is what a later fetch no longer finds. If access is lost, remove nothing from
  the review and say so.

## Staged files

- Retire a review's files only after its marks are saved and every original request has
  ended.
- Cleanup checks every active journal under the Operations lock and keeps whole batches
  that one names, or an interrupted Export would lose its source. If a journal can't be
  read, leave everything.
- Cleanup removes at most 64 files per turn and never waits for a job. The marker file
  goes last, so a failed pass is found again. Markers only name Louppe's own folders.
  They prove nothing about strange ones.

## Packaging

- Every bundle needs `NSPhotoLibraryUsageDescription` and the Photos entitlement, the
  direct one too (`Packaging/Louppe.direct.entitlements`).

## Check

`Scripts/test.sh --filter Photos`. Real library checks belong to Alex; they are under
[checks by hand](RELEASE_CHECKS.md).
