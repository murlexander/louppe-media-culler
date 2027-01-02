# Development details

Subsystem rules linked from [AGENTS.md](../AGENTS.md). Read the relevant sections
before editing; update them when behavior changes. Project-wide rules stay in
`AGENTS.md`.

## Architecture map

`LouppeApp` creates one `SessionStore` (`@MainActor ObservableObject`), keeps it
in `SessionStoreOwner`, which never publishes, and passes it to every view.

| File | Responsibility |
|---|---|
| `Sources/Louppe/App/LouppeApp.swift` | `@main`, window scene, menu-bar commands |
| `Sources/Louppe/Session/SessionStore.swift` | Main-actor ratings/counts, undo, navigation, selection, prepared filters/sort/day groups, file operations, save snapshots, recents |
| `Sources/Louppe/App/ReviewPreferences.swift` | App-domain review defaults; independent of folder session snapshots |
| `Sources/Louppe/Map/PhotoPlaces.swift`, `MapClustering.swift` | Pure coordinates, areas (date line and poles), the place filter, and grouping per zoom step |
| `Sources/Louppe/Map/MapReviewState.swift` | The map view's consent, located items and canvas while one folder is open |
| `Sources/Louppe/Map/SessionStore+Map.swift` | What clicks, ⌘A, arrows and Return reach on the map: visible items with a location |
| `Sources/Louppe/Map/MapCanvas.swift` | Every MapKit call: pins, clicks, Shift-drag, fitting and following |
| `Sources/Louppe/Folders/ConnectedDrives.swift` | Read-only physical-drive discovery, capacity snapshots, mounted-device identity, and welcome-screen refresh lifecycle |
| `Sources/Louppe/Cameras/ConnectedCameras.swift` | The only ImageCaptureCore code: finds PTP cameras; one session that lists, reads and deletes |
| `Sources/Louppe/Cameras/CameraFolder.swift` | An open camera: `readable(url, need)` gives readers a local file with the parts they need; one queue to the camera, urgent photos first |
| `Sources/Louppe/Cameras/CameraStandIns.swift` | The folder of empty files that stands for the camera's list, so scanning, ratings and filters work unchanged |
| `Sources/Louppe/Cameras/CameraFileLayout.swift` | Where a RAW format keeps its details and preview |
| `Sources/Louppe/Media/RAWEngine.swift` | The lock around the system RAW engine |
| `Sources/Louppe/Cameras/CameraMovies.swift` | Clips played from the camera through an asset resource loader |
| `Sources/Louppe/Cameras/CameraSession.swift` | The open camera's connection: refresh, reconnection, and the opening shown in the panel |
| `Sources/Louppe/Cameras/SessionStore+Camera.swift`, `CameraCleanUp.swift` | A camera's place in the session; Clean Up through the Mac's Trash |
| `Sources/Louppe/Photos/PhotosLibraryDeletion.swift`, `SessionStore+PhotosDeletion.swift` | Clean Up in an Apple Photos review: what can go, the confirmation, and the one request to PhotoKit |
| `Sources/Louppe/Folders/ConnectionSpeed.swift` | Whether a USB camera, drive or folder's drive runs below its own speed: a pure decision and read-only IORegistry lookups |
| `Sources/Louppe/Session/PreparedSessionIndex.swift` | Pure item-ID/sort/filter/group/header/location maps projected by `SessionStore`; owns stable Grid group identity and performance signposts |
| `Sources/Louppe/Session/SelectionState.swift` | Pure stable-ID/index selection authority: range, edge, toggle, rubber-band, filter intersection, and generation remapping; projected by `SessionStore` |
| `Sources/Louppe/Session/SessionRatingRecovery.swift` | Bounded full-content fingerprints, fresh descriptor/identity validation, and saved-decision recovery policy |
| `Sources/Louppe/Session/SessionPersistence.swift` | Folder identity, typed sidecar/backup outcomes, process locks, raw-byte CAS, generations, schema validation, durable actor writes |
| `Sources/Louppe/FileOperations/DurableFileIO.swift` | POSIX write/sync/rename/directory-sync boundary shared by sessions and file-operation journals |
| `Sources/Louppe/FileOperations/FileOperationJournal.swift` | Per-file durable Copy/Move/Rename/Organize/Trash/undo checkpoints, stable file identity, and launch recovery |
| `Sources/Louppe/FileOperations/CleanUpWorker.swift` | Background Trash/restore file loops, progress throttling, pair rollback, O(n+k) restoration merge |
| `Sources/Louppe/Folders/FolderScanner.swift` | Recursive scans, deterministic volume-aware RAW+companion pairing, lazy JPEG metadata, pairing projection, chronological sort |
| `Sources/Louppe/Folders/PinnedFolders.swift` | Durable identity-bound pins/bookmarks and bounded independent current/viewport positions, separate from decisions/caches |
| `Sources/Louppe/Folders/PinnedFolderPreparation.swift` | Serial, cancellable background cache warm-up for pinned folders while Welcome is idle |
| `Sources/Louppe/Folders/ArchiveFolderIndex.swift` | Exact directory manifest, deterministic native-tree nodes, pair-aware counts and subtree membership postings |
| `Sources/Louppe/Folders/ArchiveNavigationMemory.swift` | Bounded identity-bound per-folder UI positions and separate durable persistence |
| `Sources/Louppe/Folders/SessionStore+ArchiveNavigation.swift` | Folder scope, leading pane, position restore and independent UI-state save checkpoints |
| `Sources/Louppe/Folders/ArchiveMetadataIndex.swift` | Disposable revision-bound metadata observations with bounded per-folder/aggregate storage |
| `Sources/Louppe/Media/QualityCueEvidenceCache.swift` | Rebuildable per-folder clipping evidence (estimate or exact counts) under the caches root |
| `Sources/Louppe/App/ForegroundWorkCoordinator.swift` | Shared cancellable interaction admission between existing bounded worker units |
| `Sources/Louppe/Folders/SessionOpeningWorker.swift` and `SessionOpening*` helpers | Cancellable complete inventory/metadata preparation, saved-decision restoration, facets/index preparation, and opening-stage measurements before session publication |
| `Sources/Louppe/Media/ImagePipeline.swift` | ImageIO decoding, AVFoundation first frames, thumbnail memory/disk caches, prefetch |
| `Sources/Louppe/Media/JPEGDecoder.swift` | Ordinary JPEGs through the Mac's JPEG decoder and the GPU; nil means ImageIO |
| `Sources/Louppe/Media/FitPreviewCache.swift` | Decoded Fit previews within a count and byte limit; the photo used longest ago leaves first |
| `Sources/Louppe/Media/HistogramPipeline.swift` | Bounded photo-only luminance analysis plus cached Fit/phone-size clipping-warning previews |
| `Sources/Louppe/Media/CameraQualityWarnings.swift` | Pure independent ISO/shutter/near-white/near-black rules and exact evidence text |
| `Sources/Louppe/Media/QualityCueAnalysis.swift` | Small revision-bound numeric cue summaries and honest coverage states; reuses histogram workers |
| `Sources/Louppe/Media/DuplicateBurstAnalysis.swift` | Local, bounded exact-duplicate, likely-similar-preview, and capture-burst analysis for review-only groups |
| `Sources/Louppe/Media/HighResolutionImagePipeline.swift` | Lazy Core Image regions and bounded 100% tiles |
| `Sources/Louppe/Media/ZoomViewport.swift` | Pure backing-scale/normalized-position geometry and persistent non-published 100% viewport state |
| `Sources/Louppe/Media/TextPreviewLoader.swift` | Bounded actor-based Unicode text loading and native Markdown parsing for the current document |
| `Sources/Louppe/Review/TextPreviewView.swift` | Read-only serif NSTextView with selection, scrolling, and web/email links |
| `Sources/Louppe/Media/VideoSupport.swift` | Native movie metadata loading, Info's movie details, duration formatting |
| `Sources/Louppe/Media/MovieCameraDetails.swift` | What a camera wrote into a movie: model, lens, exposure, film simulation, profile |
| `Sources/Louppe/Media/VideoPlaybackController.swift` | One shared AVPlayer for Gallery/Grid playback |
| `Sources/Louppe/Media/MetadataExtractor.swift` | EXIF reading for capture dates + info panel |
| `Sources/Louppe/Export/ExportManager.swift` | Export dialog state machine: destination prompt, copy/move orchestration |
| `Sources/Louppe/Export/ExportWorker.swift` | Background copy/move loops, pair-wide collision planning and rollback |
| `Sources/Louppe/Export/ExportDestinationValidator.swift` | Export preflight: source-tree exclusion, destination permission and capacity |
| `Sources/Louppe/FileOperations/SourceOrganization.swift` | Pure source-folder hierarchy/rename, exact-path collision/XMP-family preflight, and preview planning |
| `Sources/Louppe/FileOperations/SourceOrganizationWorker.swift` | Journaled source-folder moves/renames, exact directory creation, and in-session undo restoration |
| `Sources/Louppe/FileOperations/FileRenaming.swift` | Pure filename recipes, preferred-date/fixed-time rendering, sanitization, sequencing, conflict numbering, and source-rename configuration |
| `Sources/Louppe/Session/Models.swift` | Physical `PhotoFile` records, projected `PhotoItem` groups, ratings/filter models, sidecar codables |
| `Sources/Louppe/App/RootView.swift` | Phase switch (welcome/scanning/session), `Color.appBackground` |
| `Sources/Louppe/App/WelcomeView.swift` | Start screen + cancellable scanning progress |
| `Sources/Louppe/Review/SessionView.swift` | Toolbar (incl. sort menu), export sheet, the shared Info inspector (native `.inspector`, 260–380 pt, default 280, hosted outside the Gallery/Grid switch so its tasks survive mode changes), **all single-key hotkeys** (`handleKey`) |
| `Sources/Louppe/Review/FilterView.swift` | Toolbar filter popover: metadata search, subfolder / file-type / camera / lens toggles |
| `Sources/Louppe/Review/FilterDateSection.swift` | Filter's Date taken section: range, year, or individual-date modes with independent choices |
| `Sources/Louppe/Review/GalleryView.swift` | Gallery media layout: Browser / photo |
| `Sources/Louppe/Review/BrowserView.swift` | Optional vertical thumbnail Browser with day separators |
| `Sources/Louppe/Review/GridView.swift` | Grid view, day-grouped rows, click-to-rate, rubber-band selection |
| `Sources/Louppe/Review/MetadataPanel.swift` | Info panel (filename header, photo histogram, camera, exposure row, fields) |
| `Sources/Louppe/Review/HistogramView.swift` | Photo-only histogram, RAW source tag, and the Gallery focus-peaking and clipping toggles |
| `Sources/Louppe/Review/CameraQualityWarningsView.swift` | Shared cue evidence in Info/tile popovers, accessible tile glyphs, and independent settings |
| `Sources/Louppe/Review/MediaTileView.swift` | One Browser/Grid tile: picture, badges, caption, pointer, VoiceOver |
| `Sources/Louppe/Review/MediaTileLook.swift` | A tile's colors, and the pictures of its badges |
| `Sources/Louppe/Review/MediaTileMenu.swift` | A tile's context menu |
| `Sources/Louppe/Review/ThumbnailView.swift` | Badge placement, rating badge, and the drawings for audio, text and unsupported files |
| `Sources/Louppe/Review/MediaTileAccessibility.swift` | Shared VoiceOver descriptions for Browser/Grid tiles |
| `Sources/Louppe/Review/FullImageView.swift` | Large photo with fit / 100% / phone-size zoom |
| `Sources/Louppe/Review/ActualSizeImageView.swift` | Persistent AppKit scroll view that displays source-pixel tiles and carries pan position across photos |
| `Sources/Louppe/Review/VideoPlayerView.swift` | Native AVPlayerView bridge for Gallery/Grid playback |
| `Sources/Louppe/Export/ExportView.swift` | Export dialog: setup with inline checks, confirmations, and a result with problems; the job itself runs on the progress panel |
| `Sources/Louppe/Export/ExportFlowOwner.swift` | One Export flow's owner (`SessionStore.exportFlow`): the `ExportManager`, the sidecar check and the mode a reopened sheet starts in; `presentExport` starts it and Root's sheet dismissal (`endExportFlow()`) ends it |
| `Sources/Louppe/FileOperations/OrganizeSourceView.swift` | Source-folder scope, draggable folder levels, preview and confirmation sheet |
| `Sources/Louppe/FileOperations/RenameFilesView.swift` | Single-family and metadata-batch source rename preview and confirmation sheet |
| `Sources/Louppe/Design/ReorderableRows.swift` | Shared drag-to-reorder for form rows: accent insertion line at the target gap and the matching move |
| `Tests/LouppeTests/FileOperations/CrashBoundaryTests.swift` | Kills a real process before each flush of Copy, Organize and Move, then recovers; opt-in |

Read `Docs/PERFORMANCE.md` before changing concurrency, caches, filtering, or Clean Up.

## Apple Photos sources

`PhotosLibraryService` owns PhotoKit off-main. One lazy `PHFetchResult` holds
the chooser selection, and one pinned result retains the active review's stable
membership while the chooser changes. Full-selection preparation walks lightweight
metadata serially off-main with cancellation and progress. The media provider
retains the fetch result plus asset-ID/index bindings, resolving one PHAsset on
demand. It does not retain every PHAsset or inspect every original resource.
Initial Photo/Video labels leave original filenames/codecs unavailable until
explicit original access. Albums and inclusive calendar dates narrow the query;
the chooser’s one Dates menu holds all dates, the recent ranges and chosen dates.
Last Week and Last 7 Days use the Mac’s calendar/time zone, including DST boundaries.
Normal UI opens the complete selection; bounded batch APIs remain for compatibility.

`prepareSelection` returns complete stable membership, Photos dates and restored
decisions before requesting any image bytes. It refuses clamped/incomplete client
results. `prepare` retains the bounded compatibility path.
`PhotosReviewBatch.reviewItems` bypasses folder discovery, EXIF enrichment and
file-identity validation in `SessionOpeningWorker`. Its synthetic URLs are
cache/display keys, never evidence that a local original exists. The normal
save-before-switch and publication generation barriers still own transitions.
Legacy fully staged test batches continue through the folder worker.

`PhotosMediaSession` owns the batch's representation requests, a strict 96 MiB
pixel LRU, four image lanes and 64 pending waiters. Gallery requests a
viewport-sized image capped at 2,048 pixels; realized thumbnails request their
rendered size, capped at 1,024 pixels (384 for small tiles). A replaceable neighborhood preheats at most eight local thumbnails.
Requests use `.unadjusted`/`.aspectFit`, exact target sizing and asynchronous
cancellation, including callbacks before request-ID assignment. A local
high-quality attempt precedes authorized network access; a smaller local fast
representation can still work offline; it is marked `isFallback` and asked for
again once downloads are allowed. The image cache and all view state belong
to this batch/revision, not an asset ID alone.

`PhotosGalleryView` shows a photo through `FullImageView`, as for a file, with
no bar of its own. Until the file is there, a `PhotoStandIn` gives the picture
and the photo's pixel size from PhotoKit, so Fit, the slider and 100% use the
real scale, and the picture already lies where the sharp tiles will. Zooming in
asks for the file by itself after the same 40 ms rest as a local photo; zooming
out or moving on cancels it. A loaded file stays until the person moves on, and
its lease then deletes the temporary copy. The stand-in is reported as a
preview, never as 100% detail. A Photos video shows its still with Play:
`SessionStore.photosVideoToPlay` is the request, which a second press cancels,
and `photosVideoFile` is the loaded file that the player, seek and speed commands
use. Loading shows in the toolbar's spinner; a download that takes longer than
0.6 s adds its progress above the zoom control or around Play.

`PhotosLoadProblem` turns a failure into one line with **Try Again**, or into just a
**Download from iCloud** button when the permission is missing. It sits above the
zoom control and keeps the picture. A small local stand-in always shows one of
them, so it can't pass for a blurry photo. Grid and Browser tiles have
a symbol with no button. They retry while on screen, every 15 seconds while iCloud
can't be reached, and at once when the permission is given.

One iCloud permission, `PhotosDownloadPermission`, covers pictures and originals. It
persists through injected UserDefaults as allowed, off or never asked, and never asked
counts as off. Yes to only one of the two switches from before 1.16 asks again.
Settings → Permissions also shows it, with Louppe's library access, read through
`PhotosLibraryClient.access()`, which never prompts. Active-media updates
serialize captured actor/value/revision snapshots; adoption applies latest consent
before publication. Giving the permission loads what had failed for lack of it
in the open Gallery item and the visible tiles, and nothing else.
Queued requests read current consent when provider work starts, after lane and
filename waits. Taking the permission back stops what Gallery and the tiles are
downloading; a file that Export is already copying finishes.
The chooser’s **Open** stores its switch, on for a person who was never asked; Cancel
stores nothing. Every review starts there: Rescan continues an open one.
`allowPhotosDownloads()` gives the same yes from a review. PhotoKit may itself
fetch source bytes to make an uncached representation: target size bounds
requested pixels, not network-transfer bytes. Failed/cancelled preparation keeps
the outgoing review; closed batches cancel admitted media work.
Opening a selection is a `.photosOpen` progress flow: the chooser closes at
once and the decision save and item preparation both report in the panel
(origin `.command` for Rescan, which starts without a chooser). Cancel or a
failure sets `isPhotosChooserReturnPending`; RootView reopens the chooser once
the window has no sheet, and `keepsChooserStateOnce` stops its first `load()`
from clearing the failure and the snapshot.

Zooming into a photo and playing a video acquire a private file lease. Video originals reuse `VideoMetadataExtractor` on a detached worker
in the serial original lane, propagating oriented dimensions, codec, frame rate,
duration and playability to Gallery. Failed metadata extraction leaves playback
preparation available; a successful scan can still report an unplayable video.
The 15-second scan bridge never
blocks the media actor or main actor; cancelled scans drain before file/lane
release, and cannot publish to a retired review. Membership still reads no
original or AVAsset. Batch retirement awaits original-request completion before
unpinning or deleting staging; standalone Stop remains responsive.
`PhotosResourceTransfer` streams the primary `.photo`/`.video`
resource, one request at a time, within the unchanged 5 GB aggregate staging
ceiling. Resource requests follow the same permission and have real cancellation.
Leases retain files through rendering/Copy and remove them on release. Live
Photos use their still resource; RAW+JPEG assets use Photos' primary original.
Preview review is unadjusted; no edited rendition silently replaces it. Hidden
assets retain PhotoKit's exclusion default. Info shows
what Photos records without a download: date, place, duration and, read for one
item at a time through `PhotosMediaProvider.details`, the file's own name, type
and pixel size from its `PHAssetResource`. Exif, file size and quality cues are
in the file, so their rows, Filter sections and Sort choices are absent or off,
never shown as unavailable. `SessionStore.canCompareFiles` turns off exact and
similar groups in Sort, the menu and the palette. Capture grouping uses Photos
dates without original I/O.

`PhotosReviewDecisions` persists Yes/No, stars, colors, and their timestamps in
Application Support, keyed by Photos local identifiers. Saves share the existing
coalescing, generations, Retry, Close, and Quit authority; a failed decision
checkpoint blocks discard. A bounded read, cross-process lock, fresh merge, and
durable atomic replacement preserve other batches and refuse corrupt/unknown
schemas. Writer/access sequences reject late older checkpoints. Cache physical
identities and fingerprints do not own Photos decisions.
File hashing for folder-decision recovery is skipped in Photos mode.

One-destination Copy remains available. `PhotosCopyWorker` stages, validates,
passes one leased exact original to the journaled `ExportWorker`, then releases
it before the next asset. Existing names are collision-suffixed, completed
copies survive later failure/cancellation, and progress counts originals with
per-item download progress. Total bytes are unknown upfront; capacity is checked
again for each staged original. Photos routing Copy and XMP generation are
unavailable, so Export has no mode to choose and shows the Download from iCloud
switch only if it was off; representation pixels can never enter an export plan.
The central capabilities and execution gates
refuse the Finder Trash, Move, Rename, Organize, and XMP publication for Photos batches.
Review, ratings, and Copy do not issue Photos library change requests.
There are two explicit exceptions, Add to Album and Clean Up.
`PhotosLibraryOrganizationService` runs **File → Add to Album…**: it only adds confirmed exact-ID memberships, or creates a new album
in a selected existing folder/top level. It never removes assets/memberships,
edits originals, or maps local decisions to Favorites. The read-only chooser
hierarchy retains actual collection IDs/parents; native change blocks re-fetch
IDs, authorization and collection capabilities. Transactions admit at most 200
assets serially, and atomically create/place/add the first nonempty batch.
Callbacks are followed by fresh membership/placement verification. Cancellation
waits for the current update and verification; completed additions remain.
Per-batch observations are not a whole-library snapshot or crash-proof journal.
Uncertain creation is never retried by title or automatically replayed.

SessionStore captures immutable scope/items plus source, snapshot and media-actor
identity at presentation, saves decisions before submitting, and holds shared
`activeFileOperation` through callback/verification. The operation blocks Quit,
source changes and conflicting operations, retaining the sleep assertion. It
preserves local selection, grouping, decisions and Undo. Reading albums and
the decision save show inline in the sheet ("Reading Photos albums and
folders…", "Saving review decisions…"). Once the selection is validated the
review sheet hands the `.addToAlbum` flow to the panel; its dismissal
callback finds the job running and keeps the context.
The panel's Cancel shows "Cancelling…" until PhotoKit's update is checked. A
clean addition reports in the status panel ("N items added to <album>",
`CountReportNotice`); any other report reopens the album sheet once the
window has no sheet (`isPhotosOrganizationResultPending`). Progress uses one
replaceable recorder value with 100 ms UI publication; errors and partial results
retain verified/missing/uncertain/unprocessed distinctions. PhotoKit owns these
metadata transactions; filesystem journals never claim authority over them.
Clean Up in a Photos review (`SessionStore+PhotosDeletion`) deletes through
`NativePhotosDeletionLibrary`, the only code that calls `deleteAssets`. Louppe asks
Photos which items can go, then shows the confirmation with a `PhotosDeletionPlan`.
After the confirmation it saves the decisions and builds the plan again from a fresh
fetch. It sends one request only if that plan and the live marks equal the confirmed
ones. The change block builds the plan once more and refuses the whole request if
anything differs, bursts included. macOS then asks its own question. A No there changes nothing
and reports nothing.
Deleting a burst’s cover deletes its unseen shots. What another shot takes along was
never seen on macOS, so the plan leaves out every shot of a burst unless all are named.
With limited access every shot of a burst stays. The iPhone app
(`ios/Louppe/Library/Deletion.swift`) limits only covers. PhotoKit can’t tell who added
an item to a Shared Library, so the confirmation always says who can recover it.
What counts as deleted is what a fetch after the request no longer finds. If access is
lost, nothing leaves the review and the message says so. `removeDeletedPhotos` drops
the deleted items, their selection and their undo steps. The pinned fetch result keeps
its old indexes, and `hasDeletedItems` makes Rescan select again. Stored decisions
stay, so a recovered item gets its marks back. Tests use `MockPhotosDeletion`; no test
or probe may reach a real library.
The Photos source bar is folded into Filter; its Choose Photos action waits
for popover dismissal before presenting the chooser.

Previously active cache media is
retired only after the outgoing decision barrier; abandoned marked UUID cache
folders are removed at the next preparation. At most the active and preparing
batch are retained during normal operation. Retirement and abandoned-cache pruning
retain any marked batch referenced by an active operation plan, including a
Copy interrupted before its staged checkpoint or lease-preservation callback.
Cleanup validates every active plan under the Operations lock before each
chunk of at most 64 descriptor-relative, no-follow removals.
Command workers wait off-main only for this process's current cleanup chunk and
get priority at its release; main-thread, reentrant and cross-process attempts
remain nonblocking. Cleanup never waits for command workers: contention or
unknown/unreadable journals defer the remaining pass with its marker intact.
A later ordinary cleanup reclaims batches after journal retirement.
The verified cache root opens directly, without requesting directory reads of
its ancestors. The batch marker stays until payload cleanup succeeds, so a
failed or cancelled pass remains discoverable for retry.
Markers identify disposable cache folders; they do not authenticate forged
folders or exclude arbitrary same-user namespace changes. Failed cleanup remains
best effort. Permissions require `NSPhotoLibraryUsageDescription` and the Photos entitlement
in every bundle, including the hardened-runtime Developer ID product. Direct
builds use `Packaging/Louppe.direct.entitlements`; Store builds retain their sandbox and
selected-folder entitlements in `Packaging/Louppe.entitlements`.

## File operations and recovery

- Sanctioned moves of originals. Originals are never modified or deleted, and
  never move without an explicit, confirmed command. Export's default mode only
  copies. Four owner-requested exceptions: (1) Clean Up in `SessionStore`
  (2026-07-13) moves rejected files to the macOS Trash via
  `FileManager.trashItem`, never a permanent delete, behind a confirmation
  dialog, with ⌘Z restoring the whole batch; no *single-key* hotkey for it
  (⌘⌫ trashing the selection without a dialog is the one sanctioned
  shortcut, as in Finder, and ⌘Z restores). (2) The Export dialog's
  **Move to…** mode (2026-07-21) transfers the chosen ratings' files to a
  user-selected folder after an explicit mode choice and an in-dialog
  warning; moved photos leave the session, the move is not undoable, and the
  files stay intact at the destination. (3) **Organize Source Folder…**
  (2026-08-17) moves a confirmed All/Filtered/Selected scope inside the opened
  source folder according to its previewed metadata hierarchy; it retains old
  folders, never overwrites or renames a collision, and ⌘Z restores file
  locations during the open session. (4) **Rename Files…** and the Info-panel
  pencil (2026-09-04) rename original filename stems inside their current
  folders after an exact preview or explicit single-name submission. Extensions
  and contents never change; RAW+JPEG and recognized XMP names follow as one
  journaled family, shared generated names get per-name numbers when Sequence
  is off (reserving shortened names and extension-qualified XMP too), remaining
  collisions and `.acr` companions block the plan, and ⌘Z
  restores the prior names during the open session. No other code path may
  move originals. Nothing hard-deletes, except Clean Up on a camera, which puts a
  copy in the Mac's Trash first (`CameraCleanUp`).
- Export preflight and worker preparation read exclusive-rename capability from
  the bound parent descriptor. Valid unsupported capability refuses Copy/Export
  Move before media or journals exist; unknown capability keeps the checked
  syscall boundary. ExFAT-source → APFS Copy remains supported. Source
  Organize/Rename keep their tested reduced-durability fallback.
- Route drafts retain chosen-folder access through Back and retryable errors.
  Detached preflight (including ordinary Export preflight) and workers hold
  separate leases until exit. Removal,
  replacement, reset, and dismissal release draft leases. Recent/recovery
  existence checks and bookmark refresh run with access active; failed resolution preserves
  stored evidence, and stale bookmarks refresh when possible.
- Copy, Move, Rename, Organize, Trash, and supported undo activate a
  `FileOperationJournal` before any filesystem change. Recovery verifies physical
  identity, never overwrites or infers ownership from names, and keeps unresolved
  journals retryable. **Keep Files As They Are** atomically sets aside only a
  canonical Louppe journal as `.forgotten`; it preserves contents and media and
  refuses arbitrary `.operation` files.
- Launch Trash recovery commits forward; only explicit in-session Undo restores
  media. macOS owns Trash durability: opening/syncing `.Trash`/`.Trashes` is never
  required for success. Partially checkpointed paired Trash remains nonblocking
  attention. Partial Trash Undo keeps restored originals, rescans, and reports
  failure; never move them back into protected Trash to force pair atomicity.
  Completed Export Move items stay at their destination; incomplete pairs roll back.
  An already-restored Move still flushes both affected directories before recovery
  retires its journal; a prior failed flush remains retryable. If the former
  destination directory was removed, flush its nearest surviving ancestor.
- Plan-v3 paths carry exact filesystem bytes through validation, target
  construction, and recovery. Never normalize them through Swift strings; retain
  v1/v2 compatibility. A staged Copy is written, flushed, and source-verified.
  Copy validates the opened source descriptor against the journal identity before
  and after transfer, including ctime; pathname checks alone do not prove which
  bytes were read.
  The descriptor copy reports bytes after each write and honors a confirmed Stop
  between writes; the stopped partial follows recorded-partial cleanup. Each Copy
  step is flushed once: temporary contents, its folder before staged, then the
  published folder.
- Copy clones when source and destination share one APFS volume: `fclonefileat`
  from the opened, verified source into the held folder, then today's metadata
  call, so everything but the shared blocks equals a byte copy. Nothing reads
  those blocks, so an unreadable one goes unnoticed, as in Finder. It reports its
  bytes once, a Stop takes effect right after it, and the source and space checks
  don't change. A file with any flag except hidden (locked, compressed, not
  downloaded) and any refusal take the byte copy; tests set `UF_NODUMP` for that.
- A copy of a locked photo is locked too, as in Finder. macOS won't rename or
  remove a locked file, so Copy unlocks its own temporary and locks the
  published files last, once the whole photo is copied; a crash before that leaves
  them unlocked. Rollback and recovery unlock only the exact recorded or
  byte-verified copy (`FileOperationJournal.setLock`). Originals are never
  unlocked: Move, Rename and Organize refuse a locked photo and leave it in place.
- One full flush covers two items only where they follow each other: a started or
  staged record and its folder, a copy and its folder, the two folders of a
  rename. The first gets `F_BARRIERFSYNC`, the second `F_FULLFSYNC`, which drains
  the drive (`DurableFileIO.syncTogether`). Nothing relies on either before the
  second succeeds. Both must be on one APFS volume; elsewhere, or if either call
  isn't supported, each gets its own full flush; a real error stops the job. ExFAT returns success for calls that
  `fcntl(2)` doesn't list for it, so success alone proves nothing. A
  session file and its backup each use one such pair (contents, then folder), and
  the backup is touched only after the sidecar's full flush has returned. XMP
  packets written in place keep separate full flushes.
  Recovery preserves staged/completed copies without the source volume and
  publishes verified temporaries only by exclusive rename to the planned path.
  Operation-created copy checks use volume/inode/birth/size/mtime, excluding
  provenance-related ctime changes; source checks include ctime. If `copyItem`
  throws, checkpoint a partial's identity before removal. Never delete an
  unrecorded partial by pathname. Before publishing a complete pre-staged
  temporary, revalidate the exact source and compare every byte.
- Copy, Move, Rename, Organize and their undo work in batches when the journal,
  the originals and the destination are all on APFS: whole photos, up to 32 files,
  16 folders and, where bytes are really copied, 64 MB (or one larger photo). All
  but Copy also need an internal drive (`DurableFileIO.isInternalDrive`; disk images
  and unknown answers don't count) and every file on the volume of the job's
  destination, so a pulled drive never holds more than one hidden original.
  Each phase runs for every file, then one full flush ends it: `started` records;
  temporaries; `staged` records; final names. So every file keeps the order above.
  Never let `staged` records share the temporaries' flush: a record could land
  before the bytes it vouches for, and recovery doesn't compare a staged file's
  bytes. Records of a phase are written out, held back by one barrier, then named,
  so a name never appears with torn contents. A power cut during byte copies can
  leave a batch of torn temporaries; originals are untouched and the journal stays.
  Identity checks stay per file, right before each rename. A file that fails takes
  only its own photo back; a failure that ends the job also takes back the photos
  behind it in the batch, newest first. Stop starts no new copy, finishes the
  photos already copied and rolls back the one it interrupts. Camera sources,
  ExFAT and other volumes go one file at a time with their own flushes. So do
  photos with XMP in a Move, because retiring a sidecar checks which other photos
  still use it, and a batch would already have moved those.
- Move, Rename, Organize and undo hold their photos' folders open until all of them
  are done or undone. If a folder is moved in Finder, undoing by path fails, and
  `BoundDirectory.takeBack` returns each original through the held folders: same
  device, inode, birth, size and modification date, exclusive rename, both folders
  flushed, then the `rolledBack` record. Recovery asks nothing more of a file with
  that record. If Louppe dies before the record, recovery finds the original home
  once the folder is back.
- On APFS a job's plan and its `committed` marker only stay ahead, by a barrier, of
  the rename that follows (`.creating` to `.operation`, `.operation` to `.retired`),
  and that rename's full flush covers both. If retiring fails, the marker gets its
  own full flush. Elsewhere each keeps its own flushes.
- On the exclusive-POSIX path, Move, Rename, Organize, and undo bind source,
  temporary, and target parents to open descriptors per active file. Generated
  Move XMP uses those bound writes/publication. Parent replacement stops work
  without redirecting files; changes after a rename retain an ambiguous journal.
  ExFAT's Foundation fallback and launch recovery remain path-based with identity
  checks. Organize creates and opens every destination component relative to
  its verified source root, refuses symlinks at each level, and rechecks retained
  ancestor identities before moving. Reproduce a remaining risk before broadening those paths. A source-folder
  swap in that rename window can move a same-named foreign file into the reserved
  temporary; recovery keeps it unresolved and the original stays intact. There is
  no safe fix without `RENAME_EXCL` (reproduced 4 November 2026).
- Clean Up snapshots on `SessionStore`, runs file loops in `CleanUpWorker`, then
  applies once on `SessionStore`; Export uses `ExportWorker`. Keep
  `trashItem`/`moveItem` loops off-main. During `isCleaningUp`, block item-index
  mutations, folder switching, and Quit to preserve rollback and ⌘Z.
- `activeFileOperation` is the sole authority for Clean Up, Copy, Move, Source
  Rename, and Source Organization. It blocks switching, rescan, undo, update
  checks/installation, and Quit until completion or Copy's current-pair rollback.
  It holds the idle-system-sleep assertion; recovery holds it while reconciling.
  Display sleep stays enabled; lid-close sleep cannot be blocked. Copy waits
  boundedly for the same source identity and retries only if its temporary is
  absent. Never retry over or delete an ambiguous partial; recorded partials use
  only the journal's two reserved paths. Add no independent in-flight flag.
- Active recovery excludes new work. An unresolved journal awaiting attention
  blocks only Copy, Move, Rename, Organize, Trash/Clean Up, and Trash undo.
  Review, ratings, navigation, folder open/close/rescan, saving, updates, and Quit
  remain available.
- Journal media and artifacts must be regular files. Identity capture supports
  directories; blocking opens use `O_NONBLOCK` before type checks. File
  operations keep `captureIdentity(at:)`'s fresh per-call volume lookup;
  `captureIdentity(at:volumes:)` and `identity(from:…)` serve opening barriers. Remove started
  generated partials only when their inode was durably recorded. Completed XMP
  retirement recognizes either reserved cleanup path; ambiguity preserves files.
  Fresh media-family checks also guard retirement and recovery cleanup; a newly
  present owner keeps its canonical packet or gets the verified staged packet
  restored without overwriting a collision. A missing source parent has no
  possible owners; unreadable or invalid parents still leave recovery pending.
- Organize checks scanner-visible names and hidden/package flags in preview and
  before moving. Sanitize generated hidden/package-like components and refuse
  unsafe explicit containers. Existing XMP transfers require complete ownership
  only for packets being moved; hidden same-stem media without a shared packet
  do not block Organize. Nested-stem media protect shared extension-qualified
  packets without claiming the shorter stem's canonical packet. A packet shared
  by canonical and extension-qualified names moves once, in one rollback group,
  only when every possible owner is reviewed, selected, keeps its exact name,
  and goes to the same directory.
- Rename/Organize undo retains the worker-confirmed destination identities;
  never recapture a later occupant to establish undo ownership.

## Session persistence

- Schema 7 adds optional full-byte SHA-256 fingerprints and separately validated
  recovery records. Nobody is asked about them (Alex, 1 January 2027): an earlier
  window listed 108 files, all with cleared marks. `SessionRecoveryPolicy` decides,
  after rename matching has consumed all exact originals. Same name and exact
  modification date: an app rewrote details inside the photo, so all marks stay,
  unless another unmatched file of that type in the folder shares the date (a
  renumbered burst, a ZIP with one date) or only a selection is open.
  Otherwise a record is kept and checked after Ready. Cleared marks leave no record
  and settle older ones under that name.
- Recovery records survive autosave/reopen as history,
  separately from the current file at the same path. Older app versions refuse
  schema 7 rather than silently dropping that history. Use disposable copies
  for the combined local review build.
- An unambiguous same-relative-path full-content match can restore an untouched
  current file. With other contents or no fingerprint, only stars and color follow
  the name, and the record stays for the original; Yes and No never do, because
  Clean Up deletes by them. Nothing follows on a camera or under `DCIM`, or when
  its Exif date is more than a day after the marks: cameras reuse names. Current
  decisions, stars, colors and change timestamps prevent any route from overwriting
  newer review work. Copies do not inherit old organization-origin paths.
- Recovery targets and record lists use the physical-file index, rebuilt on
  structural changes. A unique returning physical original can recover history
  under a new name; copied-and-renamed discovery remains separate work. Queue
  only touched files for later fingerprints. Clear All records its explicit
  clear timestamp on affected physical files so recovery cannot undo it. Undo
  to empty current metadata keeps pending older decisions as resolved history;
  the original undo snapshot and its timestamps remain unchanged.
- Fingerprints are included only against the snapshot's exact physical identity.
  New fingerprints are optional checkpoints, not new rating generations; they
  must not make a durable decision look unsaved or add a clean Quit dependency.
  Actual restored decisions advance the existing dirty/save authority.

- Exact (schema 3+) file IDs are the scanner's spelling: `FolderScanner.scannerURL`
  (CoreFoundation's constructor, which writes `;` as `%3B`), relative to the
  folder. The validator, nested-merge keys and predicted rename IDs use the same
  helper; never rebuild an ID with Swift's `URL(fileURLWithFileSystemRepresentation:)`.
  1.7–1.14 accepted only a literal `;`; that spelling still reads, keys and
  normalizes to `%3B`, so one file cannot hold two entries. Invalid UTF-8 names
  stay rejected, as before, and never reach a snapshot: APFS and exFAT refuse
  them, HFS+ and FAT store them as literal `%XX` text, and names another system
  wrote (a Windows unpaired surrogate on FAT/exFAT) list as non-UTF-8 bytes
  that `lstat`/`opendir` refuse.
- One file can get two IDs that differ only in Unicode form (`é` as one character,
  or as `e` and an accent): a link, other capitalization or `/private/tmp` in the
  opened path decomposes them, and so can copying to another volume. Never change
  how IDs are spelled; it would orphan saved ones. An opening respells the saved
  names and recovery records as scanned (`SessionFile.respellingNames`), only when
  some name isn't found and the folder and the session each hold one form. Two
  files, one per form, stay separate. If 1.15 or earlier saved both forms
  for one file, the older marks come back only once the file is listed in the older
  entry's spelling. That entry then becomes history, as a replaced file's does, but
  an equal date never restores its Yes or No: it may belong to another file. Nested
  sessions match either form on the same physical file.
- A folder, photo, video or audio file with such a name is left out and the rest of
  the opened folder is scanned (`FolderScanner.Inventory.leftOut`). Only the name
  bytes decide: a folder with a valid name that can't be read still fails the scan,
  and so does an opened folder with nothing else to show. `LeftOutBanner` names what
  was left out for as long as the session is Ready: a folder first if there is one,
  then a count. Each kind keeps its first ten names in byte order and a count.
  - `URL.pathExtension` is empty for such a file, so its extension is read from the
    name bytes. Text files, XMP sidecars, dotfiles and unknown types aren't reported.
  - An entry of unknown type that can't be inspected counts as a folder, because it
    may hold originals.
  - A left-out file blocks nothing. The rules below are for folders.
- While a folder is left out:
  - Clean Up, Organize, Rename, Export and Metadata (XMP) work from scanned files,
    so they never touch what is inside it.
  - Decisions already saved for files inside it stay in `.louppe_session.json` as
    retained entries, through saves and rescans. They apply again once a scan
    finds those files at the saved relative path.
  - Its files leave the metadata index and are read again once it is scanned.
  - A JPEG inside it can't make a RAW+JPEG match ambiguous, so a pair can form
    that separates after the folder is renamed.
  - Its parent stays in the Folders pane, and a `CaptureOne` folder that holds one
    isn't treated as an empty Capture One cache.
  - A schema 1–3 session with files that weren't found can't be upgraded or replaced:
    those files may be inside. `SessionStore` refuses both, the prompt offers only
    Close Folder, and Welcome offers no Open as New Session. The sidecar and backup
    keep their bytes. With every saved file present, the upgrade works as usual.
  - Names in notices are shown on one line without control or direction characters
    and shortened in the middle; help and VoiceOver give the names kept in full.
  - A rescan checks again and clears the notice when every name is readable.
- Saves use compact sorted JSON, preserving deterministic keys and every schema
  field/history. Exact bytes still own CAS lineage.
- Decoding, CAS revision reads, and encoding share a 512 MiB ceiling.
  `snapshotTooLarge` fails before locking or changing either copy. Retry keeps
  its sequence/generation; dirty Close/Quit remains unsafe.
- A visible rename after sync failure establishes observed CAS lineage only.
  Under the same transaction lock, validate exact bytes/folder before and after
  a full parent-directory sync, or secure a fully synced backup. Otherwise keep
  the live generation dirty, refuse discard, and allow the same save sequence
  to retry. Typed `DurableFileIO` errno failures retain permission, space,
  unavailable-device, and busy remedies in the warning.
- Sidecar failure may use the current Application Support backup. If both fail,
  keep the session open and show Retry Saving. Folder/session transitions and
  Quit await safety asynchronously. Never use silent `try?` persistence or a
  main-thread semaphore.
- Capture `SourceFolderIdentity` before scanning; recheck after scanning/read.
  Every save carries its `AccessContext` and compares exact raw sidecar revision
  immediately before replacement. Stable directory identity keys backups;
  actor-assigned monotonic generations order snapshots. Path and `scannedAt`
  never own current lineage.
- iCloud Drive can write a new folder's creation date back up to a few hundred
  nanoseconds off while it uploads. `SourceFolderIdentity`, pins, the folder
  index and export's `DirectoryBinding` allow 1 µs for folders; volume and inode
  stay exact, and so do file dates. A backup's file name holds the exact date, so
  `backupSessionURL(for:)` also looks under every name within that 1 µs and keeps
  using the file it finds. A backup under the current date wins over earlier
  ones. Known limit: an older version that only
  opened a read-only folder after the rounding wrote an undecided backup under
  the new date, which hides the decisions in the earlier file. Backups are not
  merged; the earlier file stays on disk.
- A stable-folder advisory lock pair (one name without the creation date, then
  the dated name that earlier versions use) spans sidecar/backup revision checks,
  replacement/fallback, and lineage update. An older version that opens the
  folder after the rounding shares no lock with a session opened before it. Give
  acquisition a short finite deadline: contention is retryable and cannot freeze
  Close/Quit.
- If a disconnected volume removes the exact opened path, advance only its
  identity-keyed backup under that lock, retaining the last proven sidecar
  revision. Never recreate the path. Preserve every ancestor's exact `lstat`
  identity: replacement folders, symlinks, non-directory ancestors, and permission
  ambiguity return `sourceFolderChanged` without changing either lineage.
- A remounted UUID-owned source may change `st_dev` only after full recapture
  proves the same UUID/folder. Absent or unreadable final folders keep strict
  device checks, preventing another card from appearing to be the missing source.
- After possible sidecar commit immediately before disconnect, adopt only that
  access's exact marked revision on reconnect; an older backup cannot bypass CAS.
  After backup rename/sync failure, Retry may adopt only exact desired bytes.
- Quit awaits active checkpoints and compares live change generation with each
  successful sidecar/backup request's captured generation. A newly opened
  generation-zero session is safe to discard; optional repair failure does not
  block Quit. Clean sessions start no I/O. Backup-only success is safe to quit
  and remains manually retryable for sidecar repair.
- Read obsolete path-keyed backups only when both current copies are absent.
  Schema 1–3 ratings migrate automatically only when every saved filename exists.
  A folder-owned legacy sidecar with a different recorded path requires **Open
  Anyway** for that exact revision, followed by rescan and filename checks.
  Unowned legacy backups or missing entries require confirmation before any
  autosave, close-save, or quit-save. Only **Open Folder and Forget Missing
  Items** discards missing entries. Close/Quit preserve both legacy copies
  byte-for-byte.

Opening merges other folders' sessions (`NestedSessionMerge`, on the opening
worker after local restoration and before any preview). Discovery records an
exact `.louppe_session.json` name in each included descendant folder during
the existing walk; ancestors are read only from a stored pin or recent bookmark
that resolves silently (`.withoutUI`, `.withoutMounting`, never refreshed or
rewritten; every pin and carried recent whose bookmark bytes record the
opened folder's volume is resolved off the main and pin actors, so a parent
renamed since it was stored still counts and its stored path decides nothing;
bookmarks on another or an unknown volume, such as an unreachable network
mount, are never resolved, so an ancestor above a mount point is not read),
starts its security scope (in both builds: reading without it could raise a
privacy prompt in the Developer ID build), and reaches the opened folder by a
no-follow descent matching its identity before any of its sidecars is read; a
second descent reads each level while its directory keeps the identity the
first one saw. Nothing above the highest such grant
or beside the opened folder is opened; no grant means no ancestor read and no
prompt. Each sidecar leaf is read relative to a verified folder descriptor
(no-follow, regular, ≤512 MiB, unchanged during the read) and validated by
the root reader's rules; only schema ≥4 `entries` with dated fields count, and
recovery history never does. Keys rebase by exact percent-encoded prefix and
require `persistedIdentityMatches` on the scanned file. Per field, the latest
date wins; the opened copy wins a tie, then the folder closest to the file;
undated foreign fields are skipped and dated clears are values. The merge is
skipped for Photos, Open as New Session, blocked/relocated/legacy-confirmation
reads, and archive navigation (it does not reopen). A real change publishes
`nestedSessionMergeSummary` (hard links count once, no notice) and marks the
session dirty once before Ready's save, unless Quit has begun or the opened
folder is not writable (`faccessat` off-main): then the merged values stay in
memory, ride the ordinary Ready save, and merge again on the next open, so a
read-only folder warns and quits exactly as without them. Save, retry and CAS
stay on the opened root's access. Other sidecars are never written. Undo
restores old dates, so a newer copy elsewhere can win on the next open.
Sidecar change dates have whole-second precision, so two changes to the same
field in the same second are an exact tie and the opened folder's copy wins.

Welcome's Pin Folder… chooser pins directly without opening/scanning/saving the
source; reviewing has no pin toolbar button. Pins and positions use their own
durable Application Support document, never a source sidecar or cache. Pin
mutations read the current validated document and update it under one finite
cross-process file lock; cached records never authorize a write. Bookmark/picker URLs retain exact scope authority. A pin's
UUID-or-conservative-device plus inode/birth identity is verified before opening
persistence/discovery and again through existing source barriers. Missing/revoked
pins remain visible with Locate/Unpin; failed resolution never falls back to path.
Stored bookmarks are resolved, verified and recreated outside the pin actor and its
file lock, so a pin on an absent server never delays another request. A result is
applied only to a pin whose ID, identity and bookmark bytes are the ones that were
checked, and never over a pin or open verified since the check began. One refresh
runs at a time; requests during it share one more. The stored list is published
before the first check, so an opened folder knows it is pinned. A pin no check has
reached is `.unchecked`: Welcome shows and opens it like an available one (after at
most half a second, so quick results never flicker), and background preparation
skips it. Opening a pin checks only that
pin (again after a new bookmark), rewrites its record only if path, name or bookmark
changed, and like Pin and Unpin keeps the other pins' last availability until the
next refresh. A failed open shows its reason before the refresh it asks for.
Current/Browser/Grid anchors require a fresh exact physical revision. Opening user
interaction supersedes saved position; dormant receipts expire on later navigation.
Position errors remain retryable and never authorize discarding decision state.

`PinnedFolderPreparation` warms pinned folders' caches while Welcome is idle (no
session open or opening, transition, recovery, file operation or Quit). Triggers:
a mount whose volume UUID matches a pin, after a 3 s settle; launch or a return
to Welcome, available pins in recent-folder order, skipping pins prepared in the
last 15 minutes (or closed in that time) unless their volume was mounted since. UUID-less pins get only
the Welcome trigger. One job runs at a time.
`PinnedFoldersPersistence.accessForPreparation` resolves and verifies the pin
without refreshing its bookmark or writing the document; the job holds its own
scope until every worker has exited. It reads no sidecar, backup, navigation
memory or pin position, and writes only the metadata cache. Any folder or Photos
open, leaving Welcome, Quit, or an unmount/rename of the job's volume cancels it
between files; opening waits at most 250 ms and Quit at most 2 s for its exit.
Kill switch: `defaults write com.alexandermarkin.louppe
disablePinnedFolderPreparation -bool YES`. XCTest stores never prepare unless a
test injects a configuration.

Archive folder browsing retains one root session and save authority. Its separate
`ArchiveNavigation.json` stores at most 32 roots, 128 positions per root and 512
expanded folders (shallowest first) under a 4 MiB ceiling, plus one previous copy. Root and directory
volume/inode/birth evidence owns reuse; physical revisions own current/viewport
anchors. Actor errors retain previous bytes and show a retryable UI warning, never
change decision safety, and never authorize source mutations. Exact
interrupted primary/previous evidence is retained independently of the next
checkpoint; recovery secures directory durability before advancing to newer UI
memory. Review bundle domains
are independent; XCTest defaults use disposable storage.

## Session state and selection

- Lazy JPEG enrichment verifies scanned identity before/after metadata I/O.
  Replacement preserves projection/decisions and offers Rescan. After completed
  RAW Trash, failed JPEG enrichment keeps old evidence without reading fresh
  bytes, removes the absent RAW, and preserves Undo.
- External-folder validation, pinned-folder bookmark resolution and recovery's
  deferred open share one source-request generation from request admission. A
  newer source choice retires pending results before any of them reaches
  discovery or save-before-switch.
- The bridged scan cancellation flag spans persistence reads and final identity
  validation. Cancelled results cannot return Ready or save a sidecar.
- Opening restores decisions and prepares facets, physical pairs and the initial
  sort index off-main. One generation-checked result becomes authoritative;
  incomplete inventory or metadata never enters the session's save authority.
  A worker-owned folder lease survives cancellation until I/O exits. Opening
  progress coalesces into one latest value, published at most every 100 ms.
  A complete, restored inventory may mount a separate read-only opening state;
  phase stays scanning and authoritative items stay empty until final validation.
  `SessionView` renders it with the Ready toolbar and panes, reading only the
  opening state and view preferences; rating, sort, filter, file and save
  controls stay disabled, and the session menus stay unavailable until Ready.
  Pinned opens can mount that state earlier from the existing metadata cache,
  after checking root identity. This provisional projection may be incomplete or
  stale, contains no decisions, and shows the shared toolbar activity indicator.
  It is never used as discovery or persistence input. Either projection opens
  on the remembered archive folder (`OpeningArchiveScope`): just before
  publication the folder memory is read for the opened root, the root path
  must still match its captured identity after that read, and the
  remembered folder, or failing that its deepest remembered ancestor, must
  have the remembered directory identity, with every component below the
  root a real directory (one `lstat` each; a symlinked ancestor never
  verifies). The state then holds only that folder's items, pair-wide and
  with subfolders as remembered, and keeps Ready's layout disabled: the
  Folders pane with the native outline showing only the path to that folder
  (names, no counts or selection), or the breadcrumb row when the pane is
  hidden. No verified folder, a failed memory read or an empty projection
  keeps All Media. Ready finds the shown folder again by directory identity, so
  one renamed since the metadata cache was written, even only in letter case, stays
  selected; its files have new IDs, so their positions are not carried over.
  Every opening starts on the current photo and the Grid or
  Browser viewport that Ready will restore: folder memory first, else, for an
  opening from a pin, its saved position, each only when that file's revision matches (a cached file
  also needs one live `lstat` that matches). A user scroll or selection
  replaces them. A rescan of an open folder keeps its filter and selection and
  shows no preview; opening a folder again after a failed opening does. When an
  opening fails, Welcome shows `openingFailureMessage`, which never asks for
  Rescan Folder.
  The toolbar's first line is "Checking folder…" (cached or remembered
  folder) or "Loading photo details…", with an archive-wide count from
  `openingProgress` only while metadata loads; the second says marking starts
  when this finishes. Toolbar items never compress, so below 1,040 points the
  status is capped: the count gives way first, then the second line truncates.
  A cached preview carries no saved decisions, so its tiles show no decision badge
  and VoiceOver reads none; Unmarked would look like lost work.
  Rescan during opening retires the running generation at once.
  Final publication transfers
  user navigation only for exact matching physical revisions; automatic cached
  positioning never supersedes freshly validated saved positions. A folder
  shown during opening that the validated index no longer has as that exact
  directory lands in All Media, which holds every item; otherwise opening
  navigation keeps it. Handed-off current and viewport anchors count only
  when Ready shows them; a selection Ready still shows outranks the
  remembered current. Opening uses
  Ready's implicit-current selection: Shift ranges from current without moving
  it, Command includes the implicit current and keeps a surviving current when
  removing it, and plain navigation or clearing returns to implicit selection.
  After browsing, the first Esc clears explicit selection or acknowledges the
  implicit current; a second Esc without navigation cancels opening.
  Handoff expands selected pairs to their physical file IDs.
  Identity passes: discovery capture, a preview barrier only when a preview
  mounts, a check after each cache miss's admission wait and read, none for
  cache hits, and one final file/folder/opened-folder barrier after all slow
  work ([table](PERFORMANCE.md#main-actor-rule)). The metadata cache is written
  after Ready and never gates it.
  Its physical viewport receipts are consumed after native restoration and expire
  on later Ready navigation, including receipts for a dormant view mode.
- Saved-decision recovery applies verified results in batches: decisions, counts
  and one sort/filter pass in the same main-actor turn, so selection, navigation
  and operation scopes never see a lagging projection. Pause, file operations,
  folder changes and Quit discard unapplied results, which stay queued for
  re-verification. `reviewStateRevision` refreshes Export's editable summary.
- Decision/star/color Undo stays within `undoMetadataByteBudgetDefault`, charged
  by reserved capacity. `undoMetadataByteBudgetLimit(physicalMemory:)` gives
  256 MiB up to 16 GB, then 2% of physical memory, capped at 2 GiB: oldest metadata steps are dropped first, the
  newest is kept, single-photo edits keep 500 steps. Clean Up, Organize and Rename
  steps are never dropped for memory; they follow only the 500-step limit.
- Reset/recompute `visibleIndices` in the same turn as replacing/emptying
  `items` (see `openFolder`). Stale indices previously crashed rescan; retain
  the bounds check in `visibleItem(at:)`.
- Sort-only changes retain ID, physical-file and recovery maps; finite metadata
  sorts reuse a validated chronological permutation. Item replacement invalidates
  that permutation before another sort can run. Quality coverage counts update
  on structural invalidation and accepted evidence, so its getter is constant-time.
- Quality filtering retains one byte of numeric cue matches per physical item
  index, prepared lazily and borrowed only during synchronous filtering. Cue
  switches reuse it; accepted measurements update their own slots. Both preference
  paths and structural/source invalidation clear it. Numeric classification shares
  the displayed warnings' inclusive rules; empty cue selection stays neutral.
  Private classification consumes already revision-accepted evidence; public UI
  access still checks revisions. No filename-set or per-photo task is created.
- Update rating counts incrementally. Structural item changes rebuild facets
  and sorted indices: call `rebuildDerivedData()` before `applyFilter()`.
- Discovery URLs, IDs, facts and identities must stay byte-identical to the
  FileManager enumerator spelling (CoreFoundation URL construction, physical
  root path, on-disk name bytes). Saved decisions, caches and sidecar matching
  key on them; `FolderScannerDiscoveryEquivalenceTests` compares both walks,
  including on exFAT and HFS+ via `LOUPPE_DISCOVERY_FIXTURE_PARENT`.
- A RAW pairs with one same-stem companion from the first tier present in
  `FolderScanner.rawCompanionExtensionTiers` (JPEG, HEIF, JPEG XL); an ambiguous
  tier pairs nothing. HEIF and JPEG XL count only in the RAW's own folder, since
  phones reuse camera names like `IMG_1234.HEIC`. "JPEG" in pair names and the XMP resolver means that
  companion, but Trash Paired JPEGs/RAWs act only on JPEG companions.
- Pairing projects physical `PhotoFile` records. Grouped scans keep hidden JPEGs
  lightweight; the first split loads missing metadata off-main, and later toggles
  reuse it without rescan. Different decisions form Mixed, treated as Unmarked
  and protected from rating-based Clean Up. Rating a pair updates both files.
  Schema 1 combined entries remain readable; schema 2 adds per-file entries,
  schema 4 physical identity, schema 5 stars/color, and schema 6 original parent
  paths to prevent nested organization layouts. Schema 7 adds content proof and
  recovery history.
- Empty `selectedIndices` means the visible current photo through `effectiveSelection`.
  Selection-wide decisions, stars and colors flush pending search before resolving
  targets, so newly hidden files cannot receive an edit.
  Asynchronous cue/group completion preserves current identity; if it is hidden,
  Gallery asks for an explicit matching item and rating commands have no target.
  `SelectionState.itemIDs` owns stable selection; `selectedIndices` projects the
  current generation. Structural changes clear both with `setSelectionIndices`
  or snapshot/remap IDs as same-folder rescan does. `applyFilter` removes hidden
  IDs from both. `ReviewCollection` owns Grid's rubber band and catches only
  visible tiles; keep the grid lazy.
- Review defaults belong to app `UserDefaults`, not sidecars. Apply layout
  defaults only on a new folder or closed session. Same-folder rescan preserves
  view, sort, and dividers. Fixed Yes/No intents (keys, palette, tile menu,
  VoiceOver) resolve through `Rating.resolvingDecisionToggle`: they clear when
  every target already has that decision, otherwise mark all (Mixed is marked);
  explicit Clear Decision stays a clear and the Info/Grid badge still cycles.
  A toggle-clear stamps `ratedAt`. Only a new mark advances: to the first
  still-visible item after the current one in the pre-decision visible order,
  never wrapping; at the end it stays, or falls back to the closest surviving
  predecessor when a filter hid it. The advance anchors at the highest display
  position among the marked targets; the current item counts only when it is
  a target, so marking it alone anchors at itself and a batch is left behind.
  `SessionView.handleKey` consumes auto-repeated matched Yes/No key-downs after
  its ownership and modifier gates, with no mutation. With advancement off, keep
  visible selection; never retain a filtered-out current photo.
- Hierarchy sort uses exact physical parent identity, natural component order,
  and stable byte tie-breaks. Root files/parents precede descendants in both
  directions; reverse changes sibling order. Full relative paths label groups;
  exact bytes identify them.
- Pair-component Clean Up tests the target's own displayed index against
  All/Filtered/Selected. Together shares one index; Separate never borrows partner
  inclusion. Counts, enablement, and worker snapshots share that predicate.
- Surviving explicit selection determines current after filter/restore. If it
  excludes the previous current, choose its first member in prepared visible
  order; empty selection uses the current-item fallback.

Folder navigation intersects prepared folder membership before ordinary filters,
prunes hidden selection and preserves the complete `items` array. All file-action
scopes, Clear All Decisions and Clear Stars and Labels use the current folder, with explicit Current Folder /
Entire Archive labels. Pair-wide membership includes an item when either physical
parent matches, counts shared ancestors once, and retains existing pair-wide worker
semantics. Folder navigation does not restart scanning or reset Pause. Structural
Organize/Rename/Undo use their existing worker-confirmed rescan, refreshing directory
identities before Ready. Native viewport callbacks carry a folder generation; retired
callbacks cannot write another folder's position. Active opening interaction takes
precedence over the remembered position; it keeps the opening's verified folder.

## Media rendering and caches

- Audio levels measure the single enabled default audio track. A disabled
  alternative that names that default as its audio fallback (iPhone spatial
  recordings) is the same recording. Other alternatives are accepted only when
  every audio track shares the enabled track's QuickTime alternate group (by
  track ID) and has a distinct language, and the audible group's default option
  has the enabled track's language (options expose no track ID; the player
  item's track `isEnabled` keeps the file's flags after a selection change).
  That analysis carries `requiresDefaultAudibleOption`, and Info's
  meters and Gallery's waveform show it only while `VideoPlaybackController`
  reports the player on the default option (automatic criteria or Info's Audio
  track menu can pick another; then they say they cover the default track only). No single enabled
  track, or tracks outside the group, mean unavailable; analysis never changes
  playback selection.

- A scan can leave a playable video or audio file without a duration (header
  read refused, timed out or cancelled). `VideoPlaybackController.duration(of:)`
  then supplies the ready player's length to the timeline and meters, the
  waveform loads it from the file, and such files use their own thumbnail
  (two wide) and audio-analysis queues so a hung one can't hold up the rest.

- `MediaKind.text` files remain standalone during pairing and use per-file review
  metadata/operations. The extension list excludes XMP and hidden sidecars.
  `TextPreviewLoader` reads/parses only the current document on one actor, caps
  reads at 1 MiB, verifies identity before/after I/O, and rejects non-regular
  files, invalid Unicode, and stale results. Native Markdown becomes serif text
  with web/email links; XML stays literal. `contentRevision` owns reader lifetime;
  ratings preserve selection/scrolling. Text never enters image decoding.
- Image requests retire cancelled waiters individually and guard completions by
  operation identity. Running lanes remain occupied until worker exit. Gallery's
  full preview publishes independently of thumbnail stand-in work. Background RAW
  quality requests bypass Info's 700 ms dwell on the same single utility lane.
  Info EXIF detail reads use `MetadataDetailPipeline`'s single lane; a retired
  waiter never starts, and a running read keeps its grant until it exits.
- Gallery owns one replaceable four-photo prefetch neighborhood, ordered by
  direction of travel and decoded one photo at a time. View/decoder changes,
  folder changes and Close cancel its admitted waiters as well as its debounce;
  navigation and zoom changes retire them once the next window has joined. Grid does not warm full previews; high-resolution
  sources warm in actual-size Gallery and for the current Fit photo after a
  dwell (JPEG XL only once 100% has been used in this process). Executing workers retain their lanes; unpromoted neighbour work holds
  at most one lane per pipeline.
  Matching-revision thumbnail pixels survive shared-cache eviction while retained
  by a cell. Optional disk writes coalesce keys and retain at most 24 MiB/96 entries,
  including the active write; saturation drops optional writes without delaying pixels.
- Fitted photo representation distinguishes a thumbnail stand-in from a ready
  full preview. The revision-bound loading state shows a small progress indicator
  within the existing zoom control until detail is ready or decoding fails.
  Warm full-image hits publish ready immediately. Its slot stays fixed and no
  progress view is instantiated at idle; source/tile loading remains separate.
- Quality checks use utility JPEG operations; Info joins/promotes shared numeric
  work. JPEG XL histograms measure the cached or decoding Fit preview. Two scheduler measurements retire before restarting; background native
  cancellation waits for executing histogram work to exit. Low Power/thermal
  backoff paces remaining batches; only pending foreground interest wakes rest.
  Explicit Pause survives threshold edits, file work and replacement until Resume.
  Evidence mutates privately with coherent batch notifications; selection priority
  consumes one frontier. Accepted filter matches flush before adaptive rest.
- `ImagePipeline.decodeImage` tries embedded JPEG previews first, then full
  decode if undersized (~160px). Preserve this fallback to prevent pixelation.
- `PhotoItem.id` survives rescans and cannot identify content. Caches and async
  thumbnail/full/metadata/histogram/100%-tile/video state follow
  `PhotoItem.contentRevision`. Disk v6 binds pixels to scanned physical identity;
  a volume UUID replaces the device number and mount root, as in the file-operation
  validators. A v6 miss renames the current identity's exact v5 entry.
  Production items reject v4/v3 bytes; identity-less compatibility still requires
  a cache timestamp at least as recent as the captured source timestamp.
- Uncached image/RAW/histogram/audio reads check `MediaSourceRevision` before/after
  I/O (volume device, inode, size, modification and birth time; not the inode
  change time, which xattrs written by Open With's recipient and permission
  changes bump; text previews compare the same way); new tiles check even with a cached lazy recipe. Validated memory hits
  avoid filesystem reads. Cold player preparation uses one bounded `lstat`;
  ready-to-play checks run off-main. Mismatch offers Rescan.
- Histogram/clipping analysis unpremultiplies nonzero alpha before luminance
  checks and repremultiplies warnings with the original alpha. Clipping previews
  retire cancelled waiters individually. The last waiter drops queued source
  pixels; running transforms retain their lane until exit, and operation identity
  prevents retired completions from consuming or caching replacement requests.
- Focus peaking (`FocusPeaking.swift`) uses only stock Core Image filters on
  the GPU. Fit measures the decoded Fit pixels already on screen (never the
  thumbnail or clipping tint), resampled to the photo's displayed size in
  1.25× steps (Fit decodes are 3,840 pixels or more; thresholds are tuned for
  display pixels), keyed by representation, pixel size and that step, and
  draws a transparent layer above the photo and clipping tint. The 100%
  canvas draws that layer only below 100%; from 100% up strokes wait for the
  tiles. While off, its
  task ID is nil, so navigation starts no work and no context exists; turning
  it off empties the layer cache and retires queued work. 100%
  bakes strokes into tiles from the lazy recipe, so filters see neighbouring
  pixels and seams match; with clipping, the source renders once with a
  margin and strokes go over the tinted tile. Strokes sit on a keyline one
  pixel wider, black at 60% as displayed from relative luminance 0.15 (sRGB
  grey 0.42), fading out by 0.10, where the tint alone has 2.8:1 or more.
  Gaps a 5 × 5 closing fills (strokes up to four pixels apart) get none, so
  dense strokes stay pink. Tiles convert the whole keyline opacity to its
  linear-light equivalent. The Info panel's Histogram
  header shows and toggles peaking beside clipping; `SessionStore.announce`
  speaks either overlay's new state.
- Keep `GalleryView`'s `FullImageView` persistent; do not add `.id(item.id)`.
  Its AppKit viewport preserves normalized inspection position across photos.
  `FullImageView` shows a picture only for the photo's current `contentRevision`,
  display mode and decoder, so a stale preview never appears.
- `RawImageRendering` supplies bounded Fit/Phone renders and lazy tiles.
  `RawDisplayMode` changes presentation keys, leaving thumbnails and linear RAW
  analysis unchanged. Labels follow completed visible pixels; fallback requires
  **Use Preview**. `AppleRawDecoder` is independent and defaults to Apple Default.
  RAW 9 requires macOS 27 and filter support, including DNG. Worker resource
  preparation times out after 15 seconds; failures stay visible. The 27.0/27.1
  SDK headers omitted RAW 9 availability annotations; 27.2 adds them. Match
  supported `9`/`9.dng` identifiers instead of strongly linking new symbols in
  the macOS 14 executable. Preview, clipping,
  source, and tile keys include the choice; changes advance generations and
  cancel stale loads before publication.
- At 100%, one source pixel maps to one backing pixel. Keep the two-operation
  tile queue, visible ring, and 128 MiB ceiling; never decode a whole 45–100 MP
  bitmap for this view. Retire per-coordinate request identities as tiles leave
  the wanted ring; late cancelled completions cannot fail renewed visible tiles.

## Native UI

- With a folder hierarchy, the leading pane header holds a two-segment native
  Browser/Folders picker (one click) and, for Folders, one Expand All/Collapse
  All toggle. Browser retains its width; Folders uses a resizable (180–420 pt,
  default 220, remembered; an AppKit splitter above the row, since SwiftUI
  gestures cannot sit over the native outline) NSOutlineView with native row reuse, disclosure,
  accessible names/counts and Include Subfolders/Show in
  Finder context actions. Grid's sidebar opens Folders in one click; choosing
  Browser from Grid returns to Gallery. The pane choice is remembered per Mac.
  Root All Media always includes descendants. Expansion restores ancestors before
  children. Collapsing a selected ancestor selects the nearest visible folder
  once, even for recursive Option-click collapse. Collapse All is presentation
  only: it keeps the current folder's path open and never changes scope. Live
  expansion is unbounded; only persisted memory keeps 512, shallowest first.
  Bulk changes use one recursive native call; recursive disclosure reports one
  final set. The outline refuses pointer-initiated first responder (Finder
  sidebar behavior) so arrows keep navigating media after a click; Tab, Full
  Keyboard Access and VoiceOver still focus it for native arrows. Entering a
  folder without a remembered position starts at its first Unmarked or Mixed item.
  Type-select is off so unassigned letters cannot jump scope. Breadcrumbs
  expose ancestors and direct/subtree scope only inside a subfolder when the
  folder tree is hidden (including Browser mode). All Media has no breadcrumb
  row. No extra key monitor or media owner.
  Folder-empty and metadata-filter-empty states remain distinct. Flat folders
  retain the original layout. Native borderless value menus retain regular
  header space; media uses the full height when breadcrumbs are redundant.
  Persistence warnings remain independently visible.
  Scoped decision snapshots and the scoped stars-or-label set update by changed
  physical-file IDs, keeping Yes/No totals and both Clear commands' enablement
  constant-time between scope/structure changes. Decision edits never reload
  outline rows; only Next Folder with Unmarked Items keeps direct Yes/No counts per folder.
  Explicit Reset Folder Navigation preserves invalid primary/previous memory
  leaves in a uniquely named sibling directory before writing fresh UI memory.

- Accessibility acceptance: Browser and Grid expose mounted cells, decisions,
  selection and custom actions in reading order after scrolling, recycling and
  RTL. Review, file dialogs, Settings, Help and media controls have named
  controls and keyboard alternatives to gestures; text editors, native controls,
  modal UI and VoiceOver keep their chords. Charts state their evidence in
  words; photo previews name the current file; playback speaks elapsed time and
  duration. Differentiate Without Color gives color labels and selection a
  non-color cue; Increase Contrast gives readable purple and stronger outlines;
  Reduce Motion and Reduce Transparency stay supported; document previews
  enlarge to 200%. Automated and structure tests do not prove accessibility:
  VoiceOver, Voice Control and Switch Control task tests stay manual (see the
  backlog's manual acceptance). The dated 29 October 2026 audit is in git history
  at `965163b:Docs/ACCESSIBILITY.md`.
- The native collection exposes unignored SwiftUI elements with closed
  parent/child links and projection reading order. Forward app presentation
  values across hosting boundaries without copying private AX context. Refresh their
  environment when assistive technology, contrast or legibility settings change.
  Keep light/dark purple and Increase Contrast variants aligned with the
  packaged native accent asset. A custom accent (Settings → General →
  Appearance) gets the same four variants from `AccentDerivation`: hue and
  chroma from the pick, OKLCH lightness moved only until the color reaches the
  contrast the purple has (5:1 on the light background, 5.5:1 on the dark one,
  7.2:1 with Increase Contrast). Grey picks gain a little chroma, colorless
  ones take the purple's hue. Native filled buttons and segmented/glass
  controls use `louppeFilledAccent` to retain contrast with their native white
  ink; foreground accents brighten in dark appearance. General Settings owns
  document-preview text size.
  `LouppeToggleStyle` delegates to the original automatic/checkbox/switch style
  with that fill, preserving native sizing, focus, labels and behavior.
  Keyboard Navigation retains Tab/Shift-Tab before any control receives focus.
  Info loads optional track groups from the current player item, preserving its
  manual choices across Gallery/Grid. macOS 26.4+ uses AVKit's subtitle/style
  menu, supplementing authored languages when absent; older systems use native
  pickers. Item identity and cancellation prevent retired media from acting.
  Track-group read failures replace the menus with a compact error and Try Again;
  a successful load with no optional groups keeps the existing empty display.

- [macOS input guidance](MACOS_INPUT.md) records the Apple touch-design review
  through macOS 27.2. `DirectTouchClickActions` attaches touch-only click
  recognizers to Grid's immediate pointer surface and both photo canvases on
  macOS 27+. Single and double taps can recognize together without delaying
  initial selection; they yield to scrolling and reject cancelled, hidden,
  out-of-bounds and modal input. Existing pointer handlers retain their latency
  and modifier-event semantics. NSScrollView owns one-finger photo panning and
  pinch zoom; Browser/Grid touch drags scroll rather than rubber-band-select.
  Native tile context menus expose Gallery, selection, Open With and the existing
  gated rating actions. Their selection/rating behavior matches the shared store;
  actions reject a changed content revision at the menu's original index.
  Custom Fit and transport targets reach 36 points; decision targets remain
  40 points. Quality-cue icons are not targets: Grid drags the photo from them.
  The main window automatically recalculates its Tab order as controls change.

- `NativeSearchField` embeds `NSSearchField` for Filter, Command Palette, Help,
  and shortcut Settings. Keep immediate binding updates, native editing and IME
  ownership, one-shot focus requests scoped to the attached key window, and
  palette commands in its field delegate. Do not add a second key monitor.
  Sort uses native menu Pickers in Filter's compact popover layout; shortcut Add uses a native Menu and mounts
  its recorder after menu tracking ends. Welcome uses the system `HelpLink`.
  `FloatingControlSurface` shares macOS 26+ glass between photo zoom and floating
  video transport, regular material on older systems, and an opaque bordered
  surface for Reduce Transparency. Interactive glass supplies native feedback
  for these control groups; Reduce Motion disables the extra interaction effect.
  This glass is the system's own, without a tint (a 60% dark tint was tried
  before 1.16 and looked black). Text on it uses primary ink, because gray and
  purple fade over bright photos.
  On macOS 26+ the Gallery video's Picture in Picture and Full Screen buttons
  share one 80 × 36-point `FloatingControlSurface` capsule (two 36-point
  buttons, 12 points from the corner); older systems keep two bordered circles.
  Inline audio controls keep their reading layout.

- `SheetForm` owns the shared dialog title/subtitle, 24-point side margins,
  regular native controls, scrolling body, and fixed action row. A sheet at
  rest has no lines: the hairline under the header and the one above the
  actions each show only while content is scrolled under that edge
  (`SheetScrolledEdges`, read with `onScrollGeometryChange` on macOS 15+;
  macOS 14 shows neither). The system scroll edge effect (`safeAreaBar`) draws
  the same hairline at rest on macOS 27.2, so it isn't used. Setup screens
  use `layout: .grouped`, sharing `LouppeSettingsForm` with Settings: one native
  Form owns scrolling, picker values align trailing, and standalone toggles use
  the system presentation. Supply direct rows and Sections, with no nested
  ScrollView/Form or custom card imitation. Reading and confirmation bodies
  retain the default scrolling layout; result steps (Export, Metadata (XMP),
  Add to Album, Rename, Organize) use `.fitted` and hug their content, with
  long details scrolling under a 420-point cap. Running jobs report on the
  glass `ProgressPanel`, never in a sheet: it shows `OperationProgressContent`
  (`OperationProgressContent.swift`) in `FloatingStatusPanelMetrics`: centered
  headline, the bar with a stop ✕ beside it, the count and centered notes
  (`OperationProgressNote`). A step without a known total shows a moving bar.
  The ✕ is `RoundCloseButton`, shared with every status panel's Close; it
  keeps the old button's name as its label and tooltip and its Escape
  shortcut (`OperationProgressStop.handlesEscape`), and steps that can't stop
  (Move, Rename, Organize) have none. Checks before any file changes stay in
  the setup sheet as an inline row in its action bar (spinner, status, count,
  and Cancel or Stop Checking in Cancel's place, with the primary action
  disabled and the setup frozen): Export's folder, XMP and routing checks,
  and Metadata (XMP)'s sidecar check. Photos
  follows the same structure as Export, Rename, and Organize, including setup and result states. Keep primary actions at the
  trailing edge and preserve each operation's warnings and confirmation gates.
  `operationSheetFrame` relies on the default sheet sizing, which follows each
  step's height; `presentationSizing(.fitted)` left the sheet window at its
  first height on macOS 27. A clean Export Copy
  or Move, and a clean Rename, Organize or restore, closes its sheet and
  reports in `SessionStatusPanel`, built like `ProgressPanel` (panel
  glass, opaque under Reduce Transparency; same position and type scale) and
  hosted in RootView (over the session, below the scanning status during a
  refresh). RootView also presents the Rename and Organize sheets and a
  result with problems (`SourceOperationProblemSheet`, requested once the
  window has no sheet), so it stays up through the refresh that swaps
  SessionView for the scanning view; returning to Welcome or opening another
  folder retires them and their outcome. A running job is a progress flow
  (`SessionStore.progressFlow`: kind, origin, id), which is the job's
  identity across sheet handoffs. Clean Up, Rename, Organize and their
  restores, Add to Album, Apple Photos opening, Export Copy and Move, and
  Metadata (XMP) writing run as flows; a job's follow-up sheet (a problem
  result, the album report, the Photos chooser after Cancel or a failure,
  the Export or XMP result) opens only once the window has no sheet, and
  the lock holds until it attaches (`followUpSheetDidAttach`). Export hands its flow (`ExportFlowOwner`) to
  the panel when files start to change: `ExportManager.state`'s `didSet`
  calls the owner in the same turn, `.working` starts the `.export` flow and
  `.publishing` the `.xmp` one (`beginExportJob`), and the setup sheet closes
  without ending the flow (`isHandedOff`). Its finish
  (`presentExportCompletion`) shows a clean Copy or Move in the status panel
  and reopens the sheet on any other result once the window has no sheet
  and recovery and its alert are done (a recovered result says what
  recovery did); a folder change or Quit cancels XMP writing with no
  report. RootView presents the Export and Add to Album sheets, so a
  reopened result stays up through the refresh that follows recovery (a
  setup sheet still closes when the session refreshes,
  `closeSetupSheetsForRefresh`); returning to Welcome or opening another
  folder retires them, their pending results and the lock
  (`retireSessionSheets`). After recovery the result says whether it
  finished or files need attention (`ExportRecoveryDisposition`). "Stop copying?" attaches at
  Root (`CopyStopConfirmation`); while it is open the panel's ✕ gives up
  Escape to it, and a Copy that finishes closes it. VoiceOver starts on
  Copy's enabled ✕ when the panel mounts. The flow ends when the
  photographer closes its sheet (`exportSheetDidDismiss`) or the session
  ends; it releases destination access and runs the Store review prompt
  (App Store builds). Rename and Organize hand off once the pre-move save
  is durable; while it runs the setup sheet's actions wait
  (`isSourceChangeSaving`, "Saving review decisions…"), and a failed save
  stays in the sheet (`SourceOperationSaveError`). Undo starts its restore
  flow only after that save; a failed one keeps the ⌘Z step and shows an
  alert with Retry (`sourceRestoreSaveFailure`). The worker's end retires the
  flow in the same turn as recovery, the status panel or the problem, which
  waits for recovery and its alert (panel, recovery overlay, alert, problem
  sheet). `isProgressFlowLocking` holds from the job's start until the
  problem sheet is done, so the window stays locked through the handoffs;
  the problem sheet is its own window, so its Done and Undo work. A flow whose origin isn't the Info pencil locks the window
  (`isProgressFlowLocking`, part of `isSessionCommandPresentationActive`):
  RootView disables its content and banners and stops their hit testing, the
  toolbar's availability turns off, the close button is disabled through
  `WindowContentLayout` (so ⌘W's `performClose` is refused too), a drop shows
  no target and is refused with "Wait for Louppe to finish…", and
  `ProgressPanelLayer` swallows every non-Command key aimed at the window
  (Tab, Space, review letters), passing Escape only to a showing, enabled ✕.
  With that ✕, Tab moves keyboard focus to it and Space then presses it, so
  Full Keyboard Access reaches it; nothing under the panel takes focus.
  The status overlay (a result panel already showing) is disabled with the
  content. AppKit monitors check the lock themselves: the zoom pill's
  double-click reads `isEnabled`, and Grid's rubber band and wheel scrolling
  stop (a drag in progress ends) while `ReviewCollection` cells are disabled.
  A dropped folder checks the opening gate before its request starts, so it
  can't open after the lock ends. Settings disables its session-changing
  sections and Check for Updates waits too. Once the panel shows,
  `isCoveredByProgressPanel` hides the content, inspector and banners from
  VoiceOver. Jobs are exclusive, so `endProgressFlow()` ends the current one.
  `ReviewCollection` rebinds its cells when `isEnabled` changes, so tiles made
  under the lock take clicks after it. The layer shows the flow's
  `ProgressPanel` after `progressPanelMountDelay` (250 ms) once the window has
  no sheet, then latches it for that job's `id` (a job that starts in the
  update another ends in waits its own delay); a job that ends sooner never
  shows, takes VoiceOver focus or announces. Each step's headline is
  announced once per job, even when the job returns to it
  (`ProgressPanelState.step`; count ticks are not steps), and the panel fades (at once with Reduce Motion). It sits after the
  `safeAreaInset`, below the recovery overlay (`ProgressLockTests`).
  The store holds one `statusNotice`,
  published as soon as the operation clears its sheet flag, whether or not
  a native sheet ever attached. `WindowSheetState` tracks whether the
  window has no attached sheet; the panel
  shows, starts its timer and is spoken once (`StatusNoticeHosting`) only
  then, so a closing sheet never covers it or cuts the announcement off. A new notice replaces the current one;
  reopening Export, Rename or Organize, another file operation, closing the
  folder or opening another dismisses it. Export's notice also ends when the
  session leaves Ready, closes after 6 seconds (paused for hover and keyboard
  focus, off under VoiceOver) and defers the Store review prompt until it
  closes. Rename and Organize notices stay
  through their same-folder refresh, showing "Refreshing the
  session…", and then close after the same 6 seconds. Their Undo (shown) and ⌘Z
  reminder (spoken) appear only while the change's own undo record is the next step
  (`isNextUndo(of:)`), and Undo runs `undoSourceChange(recordID:)`, which
  re-checks that record in the same turn; a later rating or a reload hides
  both. Undo starts the restore, whose clean result is a new panel.
  A result with problems stays in its sheet, which applies the same check to
  its own record (`SourceOrganizationOutcome.undoRecordID`,
  `isNextUndo(recordID:)`, `undoSourceChange(recordID:)`). A clean Metadata
  (XMP) or Add to Album run reports in the same panel as a title and one
  count line (`CountReportNotice`, zero counts left out), closing itself like
  Export's; stopped, partial and failed runs keep their detailed sheet.
  Recovery and Info-panel renames keep their current presentation. The
  Photos chooser reads its selection with an inline row in its action bar,
  like Export's checks.
  Welcome uses matching source buttons and the File menu's Open Folder wording.
  Help and independently presented controls use the app's accent (`Color.louppeAccent`).
  `Scripts/capture_ui.sh` provides opt-in offscreen captures of these surfaces
  with disposable media; add `--language ar` for actual Arabic/RTL text.

- Settings has three pages, General, Keyboard shortcuts and Permissions. Louppe
  draws their tabs itself (`SettingsTabs`), because macOS colors native ones
  with the packaged accent and never with the user's own. The window title names
  the page. The packaged LouppeAccent color and NSAccentColorName set what
  macOS draws, respecting a user's explicit system accent override. macOS reads that asset once, so
  what it draws itself with the system accent (focus rings such as the Filter
  search field's, text selection, menu highlights, default buttons in system
  alerts, the Folders selection while the tree has keyboard focus) stays
  purple when the user picks a custom accent. Folder icons follow it through
  the outline's tint configuration. Native search focus rings use the
  system keyboard-focus indicator color. AppKit exposes it read-only and offers
  ring type/mask controls, not a per-field color setter; preserve the native ring.
  All three pages share a 620 × 600-point content area and each owns one
  grouped scrolling form. General contains Review, new-folder defaults, RAW
  display, Accessibility, Appearance, Quality Cues, Capture bursts, Updates, Louppe Help, and Louppe info in
  that order. Permissions contains Apple Photos, folders and cameras, Apple's map and
  anonymous stats. Keyboard shortcuts contains the virtual keyboard and shortcut editor.
  RAW display and decoder preferences appear only in Settings; the Gallery zoom
  bar contains Fit, magnification and its loading indicator. All sections share
  margins and regular native control sizing. Never embed separate forms or scroll
  views inside section views. Get started opens
  the existing Help window; its guide lives only in Help. Settings retains the
  quick-start tips preference in its own Louppe Help section, without an inline
  disclosure or grouping under Capture bursts. Filter disclosure
  buttons own the full padded header row between dividers, including its edges;
  expanded controls stay outside that button. Support links
  share equal-width columns aligned leading, center, and trailing.
  Updates shows the running bundle's version/build; direct builds use Sparkle's
  existing file-operation gate and automatic-update preferences, Store builds
  open the App Store, and review builds keep updates disabled. Support reuses
  the Store tip window or direct tip URL and says in Alex's voice that
  Louppe is free and a tip supports his work if it saves people time. Settings does not start purchases.
  Shortcut subsections start collapsed. Searching or selecting a keyboard key
  reveals matching actions. The shortcut search field does not take focus when
  Settings opens or scrolls; click it to edit. VoiceOver can explicitly focus it.

- View menu Gallery/Grid/Map choices show Tab / G / M; Grid Zoom In/Out show ⌘+ / ⌘−.
  File also shows Command Palette ⌘K, Rescan ⌘R, and Export E / ⌘E; Edit shows
  Undo Z / ⌘Z and Clear All Decisions R; Clear Stars and Labels… follows it with
  no key. Photo sizes show S (100%) and A (Phone).
  Actions without a dedicated shortcut, including Fit and Close Session, have
  no invented hint. Standard macOS commands retain their system equivalents.
  `MenuShortcutColumns` uses AppKit's native key-equivalent column during explicit
  main-menu tracking, with complete saved alias strings and no attributed-title
  spacing. Plain action titles and accessibility labels remain clean. Standard
  native equivalents stay intact; temporary hint strings restore synchronously
  when tracking ends (including parent/nested menus), the app resigns, a menu or
  item detaches/replaces, or presentation tears down. No added equivalents remain
  outside menu tracking; SessionView retains ordinary keyboard ownership.
  Preference and session context changes refresh the hints; full physical-position
  descriptions remain in help. Menu structure notifications refresh synchronously
  so SwiftUI's lazy Edit/View contents are decorated before tracking draws them;
  only notifications from that tree trigger decoration. Background and detached
  menu notifications are ignored. Scheduled state/default refreshes compare the
  localized entries and menu identity before traversing; structural/tracking
  events always bypass that cache. SessionView keeps sole ownership of shortcut
  routing and its existing focus/presentation gates.
- Session key monitor. `SessionView`'s local monitor is the sole owner of session
  Command shortcuts; do not add duplicate menu `.keyboardShortcut` equivalents
  that bypass its window/focus gates. Review letters remain active after
  ordinary controls, but keyboard-focused controls keep Space, Tab, Escape, and
  arrows; editing or selecting text and modal UI keep every key. Preserve
  VoiceOver, Fn/Globe, Help, and unsupported modifier chords. Its monitor token
  belongs to the AppKit bridge attached to the live session window; do not move
  it back into SwiftUI `@State` with independent `onAppear`/`onDisappear`
  callbacks.

- Localization uses `L10n.text` with complete English messages and numbered
  interpolation slots, plus UTF-8 `Localizable.strings` in `Resources/*.lproj`.
  Catalogs cover en/es/zh-Hans/hi/pt/ar. `L10n.label` is only for explicit
  display labels shared with stable English metadata identifiers; never pass
  filenames, user text, XMP values, generated path components, storage keys,
  export grouping IDs, or journal IDs through it. Preformat numbers before
  `L10n.text` interpolation; only plural catalogs carry printf formats.
  Keep each language's keys/slots/technical tokens in sync with English.
  Translate whole sentences rather than inserting English suffixes or verbs.
  Count phrases use `L10n.plural("%lld items", count)` and per-language
  `Localizable.stringsdict` rules. The app-language bundle selects the format;
  `Locale(identifier: L10n.language)` controls plural selection and grouped
  numbers. Each count supplies a raw `Int64` for its rule and a separate display
  string (`%1$#@count1@` selects the rule, whose forms display `%2$@`).
  Additional arguments remain literal. Whole-sentence entries can own
  several independently pluralized counts with `counts: [first, second]`.
  `L10n.number` formats other integer counters in the same locale. SwiftPM
  processes these catalogs with `Resources`; packaging copies the complete
  resource bundle into the app. Stored filenames and identifiers stay unchanged.
- macOS preferred languages (including per-app overrides) select the catalog;
  unavailable keys/languages fall back to English. Traditional Chinese does
  not silently select the Simplified catalog. `LocalizedInterfaceModifier`
  applies Arabic RTL to main/Help/Settings. Shortcut glyphs retain LTR order;
  keyboard event and filesystem logic are language-independent. Locale is
  chosen at launch, following macOS's app-language relaunch behavior.
- SwiftPM's default backend builds `Louppe_Louppe.bundle` as a codeless macOS
  bundle (`Contents/Info.plist`, `Contents/Resources/<locale>.lproj`, with the
  source spelling `zh-Hans.lproj`). Its generated identifier comes from the
  checkout folder name (`app.Louppe.resources`), so `build_app.sh` copies the
  bundle into the app's `Contents/Resources` and stamps
  `com.alexandermarkin.louppe.resources` before signing.
  `Scripts/resource_bundle_metadata.sh --verify` requires that identifier,
  `BNDL`, no executable, the exact locale folders, and both catalogs per locale
  matching source after parsing (re-encoding passes, a changed key, value, type
  or plural rule fails). `verify_release.sh` runs it on the loose and archived
  apps; `Tests/run_resource_bundle_checks.sh` covers it.
- Release products live outside iCloud/File Provider, which reattaches Finder
  metadata and breaks signing: `build_app.sh`, `verify_release.sh` and
  `prepare_update_feed.sh` use `LOUPPE_SCRATCH_PATH` when set, otherwise
  `LOUPPE_RELEASE_SCRATCH_PATH` from `xcode_env.sh`. Run them in the same
  environment so the verifier and feed find Sparkle's tools from that build.
- The 2026-10-14 audit inspected all 1,600 existing entries per catalog and
  added complete messages for missed controls and operation summaries. Portuguese
  uses pt-BR consistently. Runtime template validation rejects stray braces as
  well as missing/repeated slots before inserting literal user text. Regression
  tests render every catalog value, protect technical tokens, and allow unchanged
  English only for identified brands, units, and shared words.
- `Scripts/localize_services.sh` derives Finder service labels from the same
  catalogs during packaging. It changes only staged display labels, preserving
  the service selector, folder types, port, and keyboard routing.
- No native speaker has reviewed the translations. Errors and operation names
  from macOS can stay in the system's language inside a translated message.

- `RootView` shows Alex's support letter (`SupportLetterHosting`) only
  on a quiet Welcome and never beside a result;
  [the rules](APP_STORE.md#support-letter-and-one-ask-per-launch). It counts as
  shown on appearance, however it closes. It joins the shared command gate, but opening
  anything (Finder, a drop, a recent or pinned folder) closes it first, or leaves
  an unopened one for a later launch.
- After its flexible frame, the Gallery pane clips rendering and hit testing
  to its allocated area; fitted pinch cannot overlap Browser or Info.
  Photo zoom floats inside that pane, 16 points above its bottom edge, without
  reducing the image viewport. One regular Liquid Glass capsule on macOS 26+
  is 36 points high to match native toolbar groups and contains native
  Fit, slider and magnification; the loading indicator temporarily shares the
  percentage readout's space, keeping the capsule compact with steady input
  positions and equal outer padding. RAW preferences stay in Settings.
  Older systems use regular material,
  and Reduce Transparency uses the opaque app background with a contrast border.
  A window-bound mouse monitor returns double-clicks anywhere within the visible
  capsule to Fit before native slider tracking starts. Ordinary clicks/drags
  pass through immediately; removal/detachment removes the monitor.
  The session has no bottom strip. Toolbar status shows position, the filter
  denominator, scoped Yes totals, No only when nonzero, Mixed, selection and
  grouped-review suffixes (whole localized clauses), plus the save readout. It
  opens quick-start tips only while they are enabled, using the shared
  command gate. Saving has no explainer or duplicate heading.
  Video transport, full-screen, and Picture-in-Picture stay visible during playback.
- Filter drafts parse only edited endpoints. Open/close never round-trips stored
  precision through display text; editing one bound preserves the other.
- **Selected files** (`FileSelection`): Open With, the Finder service, the Dock
  and drops accept several files of one folder. The session belongs to that
  folder and uses its sidecar, but discovery keeps only the selected names of the
  root listing and never enters a subfolder, so Clean Up, Export and filters
  can't reach other files. Their saved decisions stay in the snapshot as retained
  missing entries. A session that needs identity proof, migration or relocation
  is refused, because those flows would treat unlisted files as missing. So is
  one where a selected file took another saved file's name or decision (renamed
  outside Louppe), which only the whole folder can match. A recovery record
  attaches to a selected file only by physical identity, never by name: the
  original may be an unlisted file. A
  selection stays out of recents, folder memory, pin positions and the metadata
  cache, which describe the whole folder. Rescan keeps it; `openFolder` without
  one ends it. If macOS shared only the files (App Sandbox), `FolderOpening` uses
  the open session's or a recent folder's grant, or asks for the folder.
  Images, movies and audio register as Viewer/Alternate, so an existing default
  app stays; text files don't register, to stay out of every editor's menu.
- Finder **Open in Louppe** accepts one `public.folder` URL or the files above. The app delegate
  registers at launch and holds early requests until the SwiftUI window mounts.
  Route them through `SessionStore.openFolder` for recovery, safe switching, and
  scoped access. Review builds omit the service to prevent duplicate commands
  and port collisions.
- Dock opens and the whole main-window drop target share `FolderOpening`
  validation and visible errors. Directory reads run off-main with worker-owned
  scoped access; request identity rejects retired results and operation/dialog
  gates are checked again before opening. Finder services synchronously reject
  malformed requests and report filesystem failures in the same visible banner.
  The delegate buffers early folder events until
  launch and scene configuration are ready, then explicitly shows the main window.
  `public.folder` registration uses Viewer/Alternate, preserving Finder's default
  role. Modal UI and active file operations refuse replacement; `openFolder`
  owns the existing asynchronous save-before-switch and access lifetime.
- Single-key review bindings live in app preferences (`review.shortcuts.v1`).
  Schema 2 retains independent ordered alias arrays for layout characters and
  QWERTY positions; schema-1 custom keys migrate without discarding navigation
  defaults. Each alias has a view/media scope intersected with its action's
  availability. A key can serve two actions only in disjoint concrete contexts;
  the same model validates recording, reset, saved preferences and event routing.
  Settings groups/searches actions, adds/removes aliases, shows each key's When
  scope and identifies conflicts inline. Mode explanations live in tooltips and
  accessibility hints; action context is not repeated beneath each title.
  Recording and errors show their text only when needed. Mode/action resets preserve unrelated
  bindings. Defaults for arrows, Space and Tab use this same authority, preserving
  Gallery seeking, Grid rows and playback without duplicate hardcoded routes.
  The decoded preference cache is bounded to one immutable value behind a lock;
  validation indexes key/context claims, and defaults retain stable row IDs.
  Missing/empty preferences now start in physical-position mode, including older
  installations without a shortcut setup. Both saved schema versions retain
  their explicit mode and custom aliases. Settings includes a compact assignable-
  key map: choosing a key filters actions rather than editing assignments. Layout
  labels use the current macOS input source; physical labels name QWERTY positions.
  Input-source notifications refresh the map, without polling. Key geometry stays
  LTR in all interface languages and native buttons expose assigned actions.
  The compact ANSI Mac silhouette includes the function row, Delete, Caps Lock,
  Return and modifier keys, with equal-height rows, wide Space and split-height
  up/down arrows. The base overview accents every used key across review and
  modified shortcuts; modifier layers narrow it to their matching bindings.
  Highlights and key-filter results follow live adds, edits, removals and resets,
  using each modifier layer's input-source translation. Each scope chooser sits
  beside its binding's remove button.
  Function keys, Caps Lock, Return, Control and Option are decorative and excluded
  from accessibility navigation. Review keys and supported modified keys filter
  actions; Command and Shift keycaps preview layers.
  The traditional editor remains below the keyboard. Review includes Export,
  Clear Decisions and Undo; each disclosure header owns its full-width hit area,
  with editor controls outside it. Add, reset, remove and cancel use equal-sized
  native bordered circular buttons with regular control sizing and named
  accessibility labels. System styling supplies current macOS appearance.
  Command aliases live separately in `app.commandShortcuts.v1`; schema 1 validates
  ordered aliases for Export, Command Palette and Rescan, excluding reserved
  system/text chords. Matching is character-based independently of review mode;
  removing an alias removes its route, and resets cannot steal another action's
  keys. Standard Mac commands and modified navigation remain read-only. Menus,
  palette, Help and tooltips read this same validated authority. Its decoded
  cache is bounded to one immutable value.
  Command/Shift keycaps latch visual layers; held modifiers combine with the
  latch and release restores it. A window-owned, non-consuming flags observer
  detaches cleanly, clears on resignation and respects recording and VoiceOver.
  Modified key labels translate with actual layout flags (including Command)
  rather than assuming QWERTY. Aliases appear with related actions in the list.
  Settings captures keys in focused AppKit controls; the session
  window monitor remains the ordinary review/Command router. Directional keys, Tab
  and Space retain native-control focus ownership even after remapping. Standard Command,
  modified-arrow and Escape shortcuts keep fixed behavior. Help, menus, the palette and
  tooltips read the same bindings; physical hints identify the QWERTY position.
- Fuji film simulation is immutable scan metadata per physical file, projected
  from the primary file when paired. Color FilmMode and monochrome Saturation
  resolve together; Info and Filter reuse the indexed value. A bounded read-only
  MakerNote/container fallback handles fields ImageIO does not expose. Missing
  Saturation in a partial numeric Fuji dictionary consults the full bounded
  container before accepting a color FilmMode, preserving monochrome overrides.
  Complete numeric tags retain precedence; absent container tags retain the
  available numeric evidence, while malformed tags remain Unknown. Missing
  and unknown simulations remain distinct. Filters use the existing exclusion
  facets and selection/current-item policies without rereading files.
- The main window hides its empty native title in every phase. While visible
  it reserves about 160 points of toolbar, which moves the principal item right
  and the last buttons into the overflow menu at the session's minimum width.
- Welcome uses a short top inset and top alignment, without a large branding
  block. Help stays 24 points from bottom/trailing edges outside measured columns;
  overflow scrolling reserves its footer. The one-time usage-counts question floats
  in a `FloatingStatusPanel` centered over the bottom edge; Welcome reserves its
  measured height, so it covers no source row and never meets Help.
- Filter owns Quality cues and Capture bursts; Sort retains ordering and exact/
  similar groups. Any chosen cue intersects the ordinary facets. Browser/Grid
  glyphs take no clicks (`HoverLabel` holds a native tooltip and passes them on);
  names and values are in Info.
  Analysis statuses remain internal/filter state; tiles and Info show only matching
  cues, with no checked badge or empty quality-cues section.
  Browser/Grid cues sit inside each photo at bottom left, with stars/color at
  top left and Yes/No at top right. Grid keeps that one row. Browser lays out
  decision, stars, color and duration together
  (`TileBadgeLayout.browserBadges`): stars and color move into the spare slot
  width past a narrow portrait's trailing edge, or wrap above the cue/duration
  row, and the top row rises above a short photo, so no badge covers another
  or the cues' whole 36-point target. The side column is always trailing, so
  badges line up down the strip, and ends a badge gap above a duration that
  comes within 3 points of that edge of the media: side by side they would
  read as one line. Cue icons end at the selection outline on that side;
  where two need more than a narrow photo's width (9:16 and narrower), they
  overhang its leading edge instead. A duration
  wider than the media is centered on it, and keeps its trailing inset when
  stars and label would otherwise have to pass it. The star capsule stacks
  upright only where the column is narrower than the capsule. With
  Differentiate Without Color the column always shows a color label's one- or
  two-letter abbreviation, and a name too long for a row on the media becomes
  it too, never a bare swatch. Browser's cue icons join that layout and wrap
  to stay inside the slot.
  All visible badges share a 20-point height
  and 6-point corner inset. Cues and color labels use individual dark circles;
  stars and duration use capsules. Grid retains a 40-point decision hit target
  aligned to the visible circle, and its canvas drag gate defers to controls. High ISO uses
  the dotted `aqi.medium` glyph; it remains a metadata clue, not measured noise.
  Info shows matching cue names/values immediately below the histogram, replacing
  the shadow/highlight percentage row. No status, source, technical disclosure or
  inspection action appears in that block. Cue icons, names and values use the
  primary text color. Tile popovers share the compact rows.
  Settings owns cue rules and the saved, numeric burst interval (0.5–10 seconds).
  Filter only selects cues and toggles burst grouping; all disclosure rows share
  the same title and spacing. Each cue row has a trailing reset icon that
  restores that cue's default threshold and enabled state. Each field owns its
  reset generation so resetting one cue cannot discard another cue's draft.
  There is no explanatory note or global reset button.
  The Quality cues title uses the same regular caption/secondary style as Stars
  and Color label. Histogram RAW/Preview labels appear only for RAW primaries
  after analysis completes; JPEG, TIFF and other rendered formats have no source
  label. TIFF has no separate RAW histogram path in the current implementation.
  Photo Info keeps Captured and Time zone; fallback dates (digitized, TIFF,
  filesystem or unverified) append “estimated” to the formatted date. Date source,
  Recorded date/time and Date precision are not displayed. A capture date is the
  clock time in the file read in the Mac's zone, and the offset is only shown:
  ImageIO leaves it out for some RAWs, which would part a RAW from its JPEG. Source, fractional
  seconds and offsets remain in capture evidence for date and burst logic.
- Cue preferences have independent ISO/shutter/near-white/near-black switches and
  thresholds. Legacy combined clipping values seed both missing new fields once.
  Fixed-width numeric fields commit valid edits; disabling preserves cutoffs.
  App-local changes reclassify retained counts live without ratings or file writes.
- Welcome lists USB cameras above the drives. Only `LouppeApp` passes a real
  `CameraFinder`; tests and captures bring a fake or none, so they never touch a
  camera. Mass-storage devices (already drives) and Apple devices are left out.
  Always close the session: one left open hides some cameras until they are plugged
  in again. ImageCaptureCore names a connected camera only once per process, to the
  first browser. A second browser, or one started after a stop, stays empty, so
  `CameraFinder` keeps its browser until Louppe quits.
- macOS asks for Removable Volumes access per app when the browser starts with a
  camera connected, in both builds, and reports the camera only after Allow.
  There is no API to see a refusal. The sandbox also needs
  `com.apple.security.device.usb`; without it `ptpcamerad` refuses the app and
  nothing is asked (`/usr/bin/log show --info` names it). A driven test copy gets
  no finder, or each run would ask again.
- An open camera is a folder in Application Support, `Louppe/Cameras/<key>/<name>`,
  with one stand-in per file: its size and date, no content, mode 000. The key is a
  hash of vendor, product and serial number, so ratings are found again. A stand-in
  is rewritten only for a different photo (dates may shift by whole time zones,
  because PTP dates carry none). **Every reader of file content must go through
  `CameraFolder.readable` or `CameraFolder.asset`**, and off the main thread; one
  that forgets fails to open the file and never sees an empty photo.
- `readable` loads parts: `.details` 0.3 to 1.6 MB and `.preview` 1 to 8 MB of a
  17 to 87 MB RAW. A decode from parts must equal the decode of the whole file, so
  a preview too small for the request asks again for the whole file. Checked on 18
  RAWs from Canon, Nikon, Sony, Fujifilm, Panasonic, Olympus, Pentax, Ricoh, DJI and
  Sigma. Parts are kept in `.reading` until the folder closes, at most half of the
  free space and 40 GB; the next launch clears what a crash left. An X-T50 on USB 2
  opened 158 files in 0.03 s, read all details in 2.4 s and a preview in 0.17 s.
- Reads of 4 MB reach the cable's limit (34 MB/s on USB 2); 1 MB gave 19 MB/s, larger
  or parallel reads were no faster. Camera dates need checking: an X-T50 gives a
  modification date of UInt64.max seconds and the capture time as creation date, and
  lists no card slot.
- What stays off for a camera and why: Rename, Organize, Export's Move and Metadata
  (a camera takes no files), Open With, Share, drag, Show in Finder and pins (no file
  exists on the Mac), duplicate checks by content (they read every whole file). Clean Up
  follows `ICCameraDeviceCanDeleteOneFile`. It copies every file of a photo to the Mac's
  Trash before it deletes the first one and ends at the first problem. ImageCaptureCore
  ties a JPEG to its RAW (`pairedRawImage`, not in every connection). An X-T50 keeps the
  RAW when only the JPEG goes. Until a camera has shown that for a combination such as
  JPG and RAF on one card, the file that stays is copied to the Mac first and read back from
  the camera afterwards. Right before a deletion the start of each file is compared with
  the camera. Copies on their way wait in `.leaving`, and the next launch moves what a
  crash left there to the Trash. Files Louppe can't show block the deletion of their namesakes.
- Brands differ in what PTP makes optional. A camera that refuses to read a part
  gets `requestDownload` for whole files (`Progress.cancel()` stops it; the
  device's `cancelDownload()` alone doesn't). A Sony in MTP can list for minutes
  without a sign, hence the 15 minutes. Beyond 4 GB a Nikon Z6III never answers,
  others repeat the start of the file, and a size of UInt32.max means unknown. Only a
  Fujifilm X-T50 was tested; the rest comes from manuals and other projects' reports.
  `LOUPPE_REAL_CAMERA=1 Scripts/test.sh --filter CameraFolderTests` reads a real one.
- Welcome lists mounted physical external/removable drives read-only. Discovery
  and capacity reads run off-main. Before the picker, identity comes from Disk
  Arbitration volume/media UUIDs and BSD/mount paths; missing identity is omitted.
  No filesystem identity/timestamp reads occur before folder access. Recheck DA
  identity after capacity I/O. Mount changes invalidate pending snapshots;
  revalidate the selected device before opening the folder chooser at its root.
  Show five recents and all drives in aligned columns, adding columns as needed.
  Measured content, banners, and toolbar space determine minimum size. Cap it at
  usable display height and enable native vertical scrolling only on overflow.
  Remeasure on display/toolbar changes. Every Welcome presentation fits that
  minimum, including after Back or native frame restoration. A native edge drag
  retains the user's larger size for that presentation; content still sets its
  minimum. Without a drag, added/removed content refits the window.
  Review performs no device discovery, polling, or whole-volume scanning.
- `SessionView.toolbarContent` uses the owner's arrangement and native fixed
  `ToolbarSpacer`. The owner prefers macOS 26's small `.navigation` separation
  and wider trailing gaps. Do not add custom equal-width spacers. The Browser or
  Folders button and Info share one trailing capsule, each on its panel's side.
- Browser/Grid share `ReviewCollection`, a native vertical document with indexed
  section geometry and a bounded set of reusable cells. Stable entry and
  physical-file identities drive direct follow and viewport restoration.
  Reordering and resizing retain a visible current tile; a manually scrolled-away
  viewport keeps its own position. Grid pointer selection, decision and Play
  actions record their final current identity after synchronous filtering; only
  that identity skips follow. A transaction returning to the observed current
  cannot suppress later keyboard navigation to another item.
  Tiles follow `SessionStore` without rebuilding the collection projection, and
  each draws again only when its `MediaTileState` differs. Read-only opening supplies the same native
  bridge from its separate state owner. See `Docs/PERFORMANCE.md`.
- While a folder opens, `RootView` keeps one `SessionView` (and its single key
  monitor) mounted from the first opening preview through Ready. Its toolbar
  keeps Ready's arrangement: Folder cancels the opening, the Gallery/Grid picker,
  Browser and Info stay live, and Filter, Sort, Undo, Clear All, Clean Up and
  Export are disabled (`SessionToolbarAvailability`). `handleKey` accepts only
  navigation, Gallery/Grid, Browser, Info and Esc (clear selection, then cancel);
  every other key passes through. A remembered folder's opening shows Ready's
  Folders pane instead of the Browser: Folders (T) toggles it in Grid and
  Gallery, and Browser (Q) passes through until Ready. Info uses MetadataPanel's layout over
  scan-time fields, disabled until Ready, without starting its pipelines.
- Grid control drags use existing tile frames and fixed Rating/Play regions;
  avoid per-control `GeometryReader`. Every native multi-click Button activation
  cycles rating once. A tile's `ClickView` commits the first mouse-up
  immediately and opens only on the second click; exclusive SwiftUI single/double
  gestures delay selection.
- Share… (`OriginalFilesSharing.swift`) uses the same targets and off-main
  existence check as Open With, then `NSSharingServicePicker`. For a RAW+JPEG pair the person chooses whether the RAW goes along (`withoutPairedRAWs`). File and palette
  anchor below the toolbar's trailing end, context menus at the pointer. Export's
  button passes its snapshot's indices to `originalFileTargets(forItems:)`, which
  ignores the current view. `SharePresentation` holds read access until the
  service ends. A newer share replaces a check that still waits for its drive. Tests replace `OriginalFilesSharer.present`.
- Drag-out and Open With share `SessionStore.originalFileTargets(for:)`
  (`OriginalFileHandoff.swift`): the effective selection for File/palette; for a
  tile or the Gallery photo, the selection when it contains that item, else the
  item alone (revision-checked). Files follow prepared visible order, primary
  before companion; resolution reads no files. Ready folder sessions only:
  `photosBatch` and `photosMedia` items are excluded. Menu enablement
  (`canHandOffOriginals(_:)`) is constant-time; existence is checked off-main
  when acting, and missing originals are left out (none: no drag, an Open With
  alert). A menu whose item was replaced reports the same alert.
- `OriginalFileDragArm` serves Grid media, Browser tiles and Gallery Fit/Phone
  photos. Mouse-down records only the event and a deferred resolver (Grid also
  classifies the point), so a plain click resolves nothing and reads no files.
  The first drag past 8 points resolves the originals and starts one cancellable
  off-main sweep (one app-wide, cancelled with its gesture, at most 8 files at
  once). Each original must still match its scanned identity
  (volume, inode, size, content-modification and birth times; the inode change
  time is ignored, as in Clean Up, since opening a file elsewhere adds xattrs); a same-name
  replacement counts as missing, for Open With too. The next drag event, or the
  sweep's end while the button is still held, starts `beginDraggingSession`
  from the latest drag event,
  with one `NSURL` item per original and at most four drag images (memory
  thumbnails or one shared icon). `OriginalFileDragSource` returns only `.copy`
  in both contexts and ignores modifiers, holds a read token until the session
  ends, and makes `RootView`'s folder drop refuse Louppe's own drag. Source
  views accept the first mouse and delay window ordering; a drag calls
  `NSApp.preventWindowOrdering()`, while a plain click orders the window front
  on mouse-up as usual. No file
  promises; selection changes stay on mouse-up. `GridPointerOrigin` classifies
  each Grid down once for both owners: fitted media of a local item drags,
  letterbox/caption/gaps rubber-band, controls keep their clicks. Browser tiles
  use the same native click surface (touch single tap only, scroll-cancellable).
  `ActualSizeImageView` (100%/custom zoom) has no drag path.
- Open With: `PhotoEditorCatalog` resolves installed Lightroom Classic, Capture
  One (exact numbered IDs plus RAW/JPEG handlers matching its ID families),
  Photoshop and Preview off-main, cached for 30 seconds; becoming active only
  marks it stale, and the next Open With menu or palette build refreshes it.
  Every installed copy is
  listed, same names gain their version. `OpenWithPlan` sends one request per
  named editor, groups Default App by each file's handler, and reports missing
  or unhandled files through `originalHandoffAlert`. A plan sending more than
  `OpenWithPlan.confirmationLimit` (50) physical files is held as
  `pendingOpenWith` (a session presentation gate) behind an Open/Cancel alert,
  unless another session presentation came up while planning (then it is
  dropped). Open re-plans off-main from the held targets, sends once without
  asking again, and reports files that dropped out as missing. File → Open With follows
  Export; tile and Gallery context menus place it after selection actions;
  the palette has flat **Open with …** rows. No key equivalent. Tests inject
  `OpenWithWorkspace`.
- Info's GPS field carries a typed `PhotoGPSCoordinate` from the same read as
  its readout (a valid N/S/E/W reference sets the sign; otherwise the number
  keeps its own). A void fix (`GPSStatus` V) or exactly 0,0 keeps the readout
  but has no coordinate. **Open in Maps**, a native push button like Info's
  Rename Files…, sits below that readout and calls
  `MapsLauncher` only on click: `MKMapItem(location:address:)` on macOS 26+,
  a placemark item before, `openInMaps(launchOptions:completionHandler:)` on
  14.4+ and the synchronous call on 14.0–14.3. No geocoding or logging.
- **Camera facts of movies.** The scan asks `MovieCameraDetailsReader` after AVFoundation, as a
  bounded read of its own (`NativeMediaHeaderRead`). If it doesn't answer or can't be read, the movie opens without
  these facts and isn't stored in the index, so the next opening asks again. Model, lens, aperture,
  shutter, ISO and film simulation go into the `PhotoFile` properties that photos use, so filters, sorts, groups,
  search, Rename and Organize need no movie code. Quality cues and capture bursts stay photo-only.
  `ArchiveMetadataIndex` schema 5 holds them; older records open warm and are re-read after Ready.
  `VideoDetails` (focal length, white balance, profile, color, bit rate, sound) is read only when Info opens,
  in `MetadataDetailPipeline`, and is neither scanned nor stored.
- **Map view** (`ViewMode.map`, M). `PhotoFile.location` comes from the header read that
  opening already does: `MetadataExtractor` for images, asset metadata (ISO 6709) for video,
  `PHAsset.location` for Apple Photos. There is no second pass. `ArchiveMetadataIndex` schema 3
  keeps it. A schema 2 record still opens warm, and the check after Ready re-reads its header;
  until then the map says “Checking locations…”, and after a check that failed “Locations Not Checked”
  with Rescan Folder (`MapLocationCheck`). Coordinates exist only in memory
  and in that disposable local cache, never in a sidecar, backup, log or XMP packet.
  - `MapReviewState` (`SessionStore.mapReview`) holds the consent flag
    (`map.showsAppleMaps.v1`), the located points and the one `MapCanvas`, which lives until the folder closes so
    the position survives a visit to Gallery. No `MKMapView` exists before **Show Map**,
    or when nothing shown has a location. Fitting the map tells Apple the area that holds the
    photos, so Apple can see roughly where they were taken. The first-use text, Settings and the guide
    say so. **Show Map** is not the default button, so Return alone never contacts Apple.
    **Settings → Permissions → Apple’s map** withdraws the choice and removes the canvas at once.
  - `MapClusterLevel` groups points in Web Mercator space once per zoom step (half a
    power of two), for the whole world, off the main thread. Panning only picks pins from
    a finished level. MapKit's own clustering is unused: it regroups on the main thread while panning.
  - A pin is reused only for exactly the same members (`PhotoPin.Key`), whatever rounding does to
    its center. Clicks, menus and VoiceOver actions look up the pin's members when they run and act
    only on those that are still the same photos and still visible.
  - Every group in the window has a pin. `maximumPins` limits only the margin prepared around it.
  - `SessionStore.publishMetadataMutation` reports marked items to `MapReviewState.noteMarked`.
    The canvas keeps Yes, No and selected counts per pin and redraws only the pins that changed. Menus and
    VoiceOver values are made when asked for, so a mark costs the same with ten pins or a thousand.
  - On the map a mark or a move to the Trash reaches a selection made on purpose, or else the current
    photo while its whole pin is in view. `SessionStore.mapAdmitsAction()` is the one gate, inside `rate(_:)`,
    `setStarRating(_:)`, `setColorLabel(_:)`, `requestCleanUp` and `performCleanUp`, and ahead of Share and Open With for the selection. With the current photo off
    screen it only brings that into view. `mapHasTarget` answers menus and buttons. Actions with photos of
    their own (a pin's menu, a Browser tile) need no gate. Clear All Decisions (R) and Trash No keep their own scope.
  - `MapCanvas` judges “in view” where a running move will stop (`destination`), so a steady F, F, F
    is never swallowed while the next photo glides in. A pan, scroll or pinch by the person drops the destination.
  - In Together mode opening never reads a pair's JPEG. When the RAW has no location, a JPEG
    location from an earlier Separate opening is used if the index has it. `MapPointSet.unreadPartners` counts the rest.
  - The map's shortcut is saved in its own `mapBindings` field. Louppe 1.15 and 1.16 drop all custom
    shortcuts when `layoutBindings` or `physicalBindings` names an action they do not know. Give
    every later action the same treatment.
  - `MovieUserDataLocation` reads `©xyz` and `loci` from MP4 and 3GP headers, which AVFoundation leaves out.
  - A white sheet at the overlay level under the names mutes the light map. Offscreen captures
    can only imitate it.
  - `MapCanvasView` reads clicks in a local event monitor. Gesture recognizers beside MapKit's
    own lose a quick click on another pin during the double-click interval.
  - `PhotoFilter.place` (`PlaceFilter`) is an area or “without a location”. It is an
    ordinary facet: never saved, not undoable, kept by a rescan and cleared by Reset
    or by closing the folder. `GeoArea` may cross the date line.
  - Map is never the starting view, and it opens only at Ready. Selecting elsewhere moves the map only
    if the pin is out of view or under the controls, and never changes the zoom.
  - MapKit stops gliding and placing pins five seconds after a hidden window got its content. Longer map
    tests call `MapTestWindow.wake()`. Seen with a bare `MKMapView`; not yet checked in a window on screen.
  - A hidden window can't draw MapKit's Metal layer. `Support/MapCapture.swift` puts an
    `MKMapSnapshotter` image under the live pins for `session-map-*` captures, and
    `OffscreenCapture` takes these from the window server so glass and MapKit's buttons are real.
- `PersistentVerticalScroller` keeps the native legacy scroller and gutter.
  Never substitute a hand-drawn subclass. Resolve mounted scroll views
  synchronously and coalesce initial deferred lookup to avoid queued work
  delaying the indicator. Browser slots are 102 × 80 points, and it constrains
  its padded thumbnail column to the 122-point clip width, excluding the
  native gutter. Its flexible outer
  document retains the full native pane width for short folders; only an empty
  gutter-width tail extends outside the clip. Align the column at physical X=0
  in both LTR and RTL, and keep the bridge on the column before this wrapper.
  Grid constrains its tile document to the current pane width minus that
  gutter. Both views use the flexible outer wrapper with their bridge attached
  to the actual content before it. Short documents extend one layout point past
  the viewport height. Preserve both this viewport guard and the flexible wrapper:
  a short native viewport can otherwise shrink to the content width, subtract
  the legacy gutter again, and leave 17 points of sideways travel.
  This preserves bounded content and adds at most one layout point of vertical
  range when content fits. Empty/filter messages stay outside the tile scroller.
  Native configuration repairs horizontal-scroller/elasticity drift too. Those
  flags alone do not lock the axis: the mounted bridge observes clip bounds
  synchronously and resets only X to zero, preserving Y and native clip/scroller
  identity. Observation detaches/rebinds with the bridge and cannot restart after
  dismantling. No global event monitor or SwiftUI scroll-state publication is used.
  Column navigation uses the same available width across resizing and thumbnail
  changes. Native regressions include short/long grids, Info, RTL, display scales,
  thumbnail sizes, and horizontal bounds; exclude hidden cached tile frames.
  Include large windows (1512 points) with Info visible so the Grid's last
  column cannot hide under the scrollbar. Hiding the horizontal scroller or
  disabling elasticity alone does not lock the axis; never fix it by clipping
  thumbnails or disabling scrolling. Don't replace input tests with assertions
  about hidden scrollers or pre-constrained bounds. For scroll/layout changes,
  check both views in the installed app with horizontal and diagonal gestures
  when the desktop is handed over; otherwise report that check as not run.
  Run BrowserScrollTests, GridScrollTests and PersistentVerticalScrollerTests
  before every installation; exercise unconstrained offsets and pixel wheel/
  momentum events as well as settled geometry and vertical follow-navigation.
- The Grid's scroller date label (`ReviewCollectionKnobLabel`) observes the
  stock scroller; never subclass or replace it. A window-scoped local monitor
  arms only when the original press hits the knob (`testPart`), before
  jump-to-click can move the knob; the scroll view's live-scroll notifications
  then show, update and hide it inside AppKit's tracking loop. AppKit may post
  that lifecycle twice per drag. It applies only to Grid sorted by capture date
  outside Grouped Review, names the first visible item's month (O(log sections)
  `firstVisiblePosition`, matching the viewport receipt) with
  `AppDateFormat.yearAndMonth` or “Unknown date” (the key Grid group headers and
  the Date filter use), and sits inboard of the actual scroller frame, which
  follows the app-wide direction (left in Arabic), not SwiftUI's. The overlay ignores hits, AX and focus; the month is the scroller's
  accessibility value description only while it is shown. With no visible
  entry the label hides and the scroller's own value returns at once. Each
  newly exposed first row costs one month format and each month change one
  re-host and fit; both measured too cheap to cache. Its real-event tests
  feed drags from an event-tracking timer, because the nested loop coalesces
  queued drags, and prove the left gutter in a child process launched with
  right-to-left direction, because AppKit caches the app direction at first use.
- View → Gallery/Grid uses an inline native picker bound to the focused
  session’s view mode, with the existing presentation gate and no duplicate
  key equivalents. Toolbar, menu, and G/Tab stay synchronized.
- `RootView` owns `WindowContentLayout`: Welcome uses its measured minimum
  and first Ready expands to the usable display frame. Back opens compact
  Welcome while retaining the review frame for the next Ready presentation.
  Replacement-folder scans preserve the chosen review frame.
  Welcome/Scanning use
  `.fullSizeContentView`; Ready restores session minimum and removes full-size
  content so photos stay below the toolbar. Manual session size persists until
  display changes. A real unified `LaunchToolbarTitle` supplies macOS 26's native
  large corners; never fake them with a window mask.
- `RootView` owns one drop target over the whole window; Welcome's dashed chooser
  is visual. Share dropped-item validation/errors across every phase.
- Square thumbnails letterbox (`fit`) to preserve the whole photo and prevent
  portrait overflow.

### Design components

Use shared components and named constants for repeated layouts; keep native controls,
grouped Forms, semantic colors and system text styles native, with no global spacing
or font token scale. `SourceConventionsTests` guards these conventions.

| Use | For |
| --- | --- |
| [`Palette.swift`](../Sources/Louppe/Design/Palette.swift) | App background, foreground accent and filled-control accent, including the hand-tuned purple's appearance/contrast variants. |
| [`AccentPalette` / `AccentDerivation`](../Sources/Louppe/Design/AccentPalette.swift) | The four variants of the accent; pure OKLCH derivation for a custom color, with its contrast targets and clamps. |
| [`LouppeAccentStore`](../Sources/Louppe/Design/LouppeAccentStore.swift) | The one owner of the accent choice (`appearance.accent`). `Color.louppeAccent` reads it, so view bodies re-run on a change; nothing else observes the preference. |
| [`LouppeToggleStyle`](../Sources/Louppe/Design/LouppeToggleStyle.swift) | Native automatic, checkbox or switch toggles with readable white ink. |
| [`CompactToolbarPopover`](../Sources/Louppe/Design/CompactToolbarPopover.swift) | Sort/Filter heading with Reset icon, compact margins and width; no Done button, Esc closes. |
| [`louppePopoverSurface()`](../Sources/Louppe/Design/PopoverSurface.swift) | Every popover's background (thick material filling the popover, arrow included) and accent; applied last, after padding and frame; 14-point margins. |
| [`PopoverScrollView`](../Sources/Louppe/Design/PopoverScrollView.swift) | Scrolling rows in a toolbar popover: rows end on the content edge, and a small native scroller sits in the physical-right margin (LTR and RTL, overlay and always-shown scroll bars). |
| [`FullWidthDisclosureStyle`](../Sources/Louppe/Design/FullWidthDisclosureStyle.swift) | Native `DisclosureGroup` rows (Filter, Keyboard shortcuts) whose whole header row toggles, in LTR and RTL. |
| [`RoundAccessoryButton`](../Sources/Louppe/Design/AccessoryButton.swift) | Round bordered 24-point icon button inside panels, sheets and popovers (Reset, Remove, Help, Add). Buttons over photos and video are not this one: native glass circles the system sizes on macOS 26+, bordered circles earlier. `hitTarget` adds an invisible larger hit area without growing the row (Organize Remove: 36 pt); `roundAccessoryBezel` makes a round `Menu` match. |
| [`settingsNumericFieldAppearance()`](../Sources/Louppe/Design/NumericFieldAppearance.swift) | Trailing 76-point rounded numeric fields in Settings; callers own their drafts and commits. |
| [`ShortcutHint`](../Sources/Louppe/Design/ShortcutHint.swift) | Read-only, left-to-right monospaced shortcut hints for the palette and Help. |
| [`ValueMenu`](../Sources/Louppe/Design/ValueMenu.swift) | Borderless current-value picker with primary ink and a 22-point minimum label target. |
| [`LabeledReadout`](../Sources/Louppe/Design/LabeledReadout.swift) | Caption/value pairs read as one accessibility element. |
| [`MediaBadgeBackdrop`](../Sources/Louppe/Design/MediaBadgeBackdrop.swift) | Dark media-overlay badge surfaces respecting contrast and transparency preferences. |
| [`ReviewCollectionMetrics`](../Sources/Louppe/Design/ReviewCollectionMetrics.swift) | Browser/Grid geometry shared by rendering, measurement and keyboard navigation. |
| [`ReviewEmptyState` / `ReviewEmptyStateView`](../Sources/Louppe/Design/ReviewEmptyState.swift) | Session, grouped-review, folder and filter empty states with their remedies. |
| [`ReviewTileMetrics` / `reviewTileSelectionOutline`](../Sources/Louppe/Design/ReviewTileSelection.swift) | Ready/opening media corners and current/selected outlines; active purple and the system's neutral inactive-selection color. |
| [`AdaptiveControlLayout`](../Sources/Louppe/Design/AdaptiveControlLayout.swift) | Native-width rows or one aligned action column, without replacing children. Wide layouts keep trailing actions together; narrow layouts put each action on its own row, using equal-width native buttons on macOS 26+ and fitted native buttons on older systems. Banners reserve readable message space. |
| [`SheetActions` / `SheetCancelButton` / `SheetPrimaryButton`](../Sources/Louppe/Design/SheetActions.swift) | Adaptive leading/trailing actions, cancel-role Escape, and primary actions with explicit `runsOnReturn` and caller-owned gates. |
| [`ExportPresetPicker` / `ExportDecisionsRow`](../Sources/Louppe/Export/ExportSelectionRows.swift) | Export's Preset row (matching preset or Custom) and its Decisions row of checkboxes. |
| [`OperationProgressContent` / `RoundCloseButton`](../Sources/Louppe/Design/OperationProgressContent.swift) | Every running job's panel content, shown by `ProgressPanel` on panel glass: centered headline that is the VoiceOver heading, bar with the stop ✕ beside it, count, centered notes. Escape runs every ✕ unless a confirmation owns it (`handlesEscape`); Copy's asks first. A step without a known total shows a moving bar. `RoundCloseButton` is that ✕ and every status panel's Close: a 24-point bezel with a 36-point hit square; `RoundCloseButton.glyphTint` switches its color in one place. |
| [`SourceOperationProblemSheet`](../Sources/Louppe/Design/SourceOperationProblemSheet.swift) | A Rename, Organize or restore result with problems, in its own RootView sheet; `KeepOpenNote` names each job's keep-open line. |
| [`SourceFileOperationOutcomeView`](../Sources/Louppe/Design/SourceFileOperationOutcomeView.swift) | Rename/Organize results with problems: errors, and Undo bound to the change's own undo record. |
| [`StatusBanner`](../Sources/Louppe/Design/StatusBanner.swift) | Notice/warning strips with remedies alongside or below the message, paired dismissal label/action, optional VoiceOver label and explicit focus on appear; `.inline` for a notice under pane content (no divider; actions in one trailing row, or an equal-width column); `.column` for a strip inside an already padded column (no side margin, e.g. Welcome). |
| [`SessionPrincipalStatus`](../Sources/Louppe/Folders/OpeningSessionContent.swift) | Toolbar status shared by opening and Ready sessions. |
| [`SheetForm`](../Sources/Louppe/Design/SheetForm.swift) | Dialog title/subtitle, body and fixed action area, with a hairline at the header or the actions only while content is scrolled under it; grouped setup, scrolling reading content, or `.fitted` result steps that `operationSheetFrame` sizes to their content (body up to 420 points, then it scrolls above the fixed actions). `SheetCountRow` is the review and result sheets' one count row; `voiceOverFocusOnAppear` moves VoiceOver to a result's summary, which leaves out the title the heading reads (`SpokenSummary.belowHeading`). |
| [`LouppeSettingsForm`](../Sources/Louppe/Design/LouppeSettingsForm.swift) | One native grouped form for Settings and setup sheets. `marginEdges` drops the top and bottom margin inside `SheetForm`, so rows leave at its hairlines. |
| [`SessionStatusPanel`](../Sources/Louppe/Design/SessionStatusPanel.swift) | Finished-operation panel over the session (Export, Rename, Organize, restore): title, detail, extra lines, a refreshing line, one action and the Close ✕; optional self-close. |
| [`FloatingControlSurface`](../Sources/Louppe/Design/FloatingControlSurface.swift) | Interactive control glass, passive panel glass (Clean Up progress, `SessionStatusPanel`, recovery, folder drop, the Grid scroller's month label), an opaque hairline card for text-heavy messages over photos (`.message`). Before macOS 26 controls use regular material; panels use the opaque bordered card, as under Reduce Transparency. |
| [`FloatingStatusPanel`](../Sources/Louppe/Design/FloatingStatusPanel.swift) | The status panels' one container (280-point width, 8-point spacing, 18-point padding, 12-point corners) and their heading title, shared by Clean Up progress and `SessionStatusPanel`. `ProgressPanel` uses it too. |
| [`NativeSearchField`](../Sources/Louppe/Design/NativeSearchField.swift) | Native search editing, IME and scoped focus without another key monitor. |
| [`ArchiveNavigationHeader`](../Sources/Louppe/Folders/ArchiveNavigationViews.swift) | Folder navigation and breadcrumb header. |
| [`ReviewCollection`](../Sources/Louppe/Review/ReviewCollection.swift) / [`PersistentVerticalScroller`](../Sources/Louppe/Review/PersistentVerticalScroller.swift) | Reused native review cells and vertical scrolling with a stable gutter. |
| [`PhotoPinView`](../Sources/Louppe/Map/PhotoPinView.swift) | A photo or group on the map: a pointer to the spot, an accent outline when current or selected, a count, decisions as a small bar on a group or a badge on one photo. |
| [`TileBadgeLayout` / `RatingBadge`](../Sources/Louppe/Review/ThumbnailView.swift) / [`ReviewGridCaption`](../Sources/Louppe/Review/ReviewCollectionGeometry.swift) | Media badge geometry, decisions and Grid filenames. |
| [`WelcomeSourceRow`](../Sources/Louppe/App/WelcomeView.swift) | Aligned Welcome source buttons and supporting details. |
| [`MediaTileAccessibility`](../Sources/Louppe/Review/MediaTileAccessibility.swift) | Shared spoken media/rating descriptions and review actions. |
| [`DirectTouchClickActions`](../Sources/Louppe/Review/DirectTouchClickActions.swift) | Touch-only single/double taps that yield to native scrolling. |
| [`LocalizedInterface`](../Sources/Louppe/App/LocalizedInterface.swift) / [`L10n`](../Sources/Louppe/App/Localization.swift) | Interface language/direction and complete localized presentation messages. `L10n.paragraph` keeps a standalone Arabic sentence that starts with a Latin name (“Louppe …”) right-to-left. |

## Agent environment

Facts about the toolchain and macOS that agents keep rediscovering. Machine
state (permissions, lock, running copies) changes; `Scripts/doctor.sh` probes it
live instead.

- Use full Xcode with its own SDK. The Command Line Tools lack XCTest and the
  SwiftUI macro plugin, and an inherited Command Line Tools `SDKROOT` fails the
  build even when `DEVELOPER_DIR` is right. `Scripts/lib/xcode_env.sh` pins both;
  never work around toolchain errors with an older SDK, which compiles out
  current SwiftUI styling.
- `swift build`/`swift test`, packaging and the speed and XMP runners use
  SwiftPM's default backend; Xcode 27 deprecates `--build-system native`.
  Build products must live outside the iCloud/File Provider folder
  (`--scratch-path`, set by `xcode_env.sh` per checkout).
- iCloud reattaches Finder metadata to bundles in `dist/` after signing, which
  breaks `codesign --verify`. Verify and install from a copy staged outside iCloud
  (`install_local.sh` does). Fixture copies made inside iCloud can inherit hidden
  flags; copy fixtures to `/private/tmp`.
- `swift test -c release` does not compile (tests use debug-only hooks). Measure
  optimized timing with the packaged app or `Tests/run_speed_tests.sh`.
- Fixed-format `DateFormatter` parsing needs `Locale(identifier: "en_US_POSIX")`;
  otherwise a 12-hour system clock setting makes it return nil.
- Offscreen captures (hidden window plus `cacheDisplay`) render the inactive
  window appearance: grey traffic lights and muted selection. Session toolbars
  appear only when hosted in `NSHostingController` with
  `sceneBridgingOptions = [.toolbars, .title]`. `capture_ui.sh` handles both.
  `--accent <RRGGBB>` captures any scenario in a custom accent without saving it.
  Default mode keeps its offscreen focus fuses even in CI. Opt-in
  `Scripts/capture_ui.sh --live --foreground` (or `LOUPPE_FOREGROUND_UI=1`)
  requires a desktop handover and macOS 14.4+. It centers and activates a real
  window on the main display, presents Sort/Filter from the session toolbar and
  Rename/Organize as attached sheets, and captures their union at 2× through
  ScreenCaptureKit's current-process filter without Screen Recording permission.
  It waits for stable rendered pixels, closes its windows, restores the previous
  frontmost app and asserts restoration, including on capture failure. Live files
  use `-live-active.png` and their index labels them “live, active window”; default
  offscreen files retain their inactive warning. Both modes support the same
  scenario selections, appearance and pair options. Generated fixtures are for
  UI review, not publication.
- Content-sized popovers round their window to whole points. Content of
  fractional height (a 16.42-point checkbox) then stops short of the arrow, and
  a background attached to it leaves the arrow as lighter glass;
  `louppePopoverSurface()` fills the popover first. A
  non-activating window just above the desktop, behind every app, still composes
  real glass for ScreenCaptureKit (inactive look), so arrow and body pixels can
  be compared without a handover.
- Launch Services hands `open` to an already-running instance and drops the new
  environment. Before trusting a launch check, confirm the PID's executable path.
  `LOUPPE_BACKGROUND_LAUNCH=1` launches without activating and keeps the opened
  folder out of Recents.
- The official app identity shares the user's preferences, Recents and folder
  grants. Smoke launches use disposable folders and the background launch. A
  separate review identity has its own grants and pins, so anything pinned there
  must be reconnected in the official app.
- Accessibility trust and Screen Recording are separate permissions. Without
  Screen Recording `screencapture` fails, though app-bound screenshots from some
  agent tools still work. Probe once per session; don't trust an older note.
- While the screen is locked, AX window queries return the application element
  and hit-tests fail; diagnose the lock (`doctor.sh`) before suspecting code.
  Synthetic CGEvents reset the system idle timer, so idle time can't detect a
  returning user after you have posted events.
- Driving the live app with AX or CGEvents takes the desktop: only after the
  owner hands it over, with Louppe frontmost and owning the target point before
  any positional event. Switch views with the toolbar Gallery/Grid segments
  (AXPress), not Tab, which moves focus. Close any menu, sheet or Accessibility
  Inspector you opened before handing the desktop back.
- Scripts run in zsh without the agent's interactive helpers: quote globs
  (`--include='*.swift'`), and use `grep`/`find`, since `rg` may be missing.
