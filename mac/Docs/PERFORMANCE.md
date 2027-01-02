# Performance architecture

Ownership and resource limits for scanning, filtering, decoding, persistence,
and Clean Up. Read the relevant sections before editing.

## Repeatable speed measurements

Run `./Tests/run_speed_tests.sh` for optimized statistical baselines, candidate
equivalence, real JPEG I/O and optional RAW measurements. See
[the runner guide](SPEED_TESTS.md) and
[the 12 October 2026 inspection](Archive/2026-10-12/PERFORMANCE_REVIEW_2026-10-12.md) and
[implemented results](Archive/2026-10-12/PERFORMANCE_IMPLEMENTATION_2026-10-12.md) for evidence,
limits and the implementation acceptance list. These complement the existing
71 safety checks.

For checkpoint capture alone, run
`Tests/run_performance_checks.sh --snapshot-only --optimized` (omit
`--optimized` for the unoptimized comparison). It uses the same 100,000-file
fixture, excludes one warmup, then prints seven main-actor capture and detached
construction samples. `LOUPPE_SNAPSHOT_REPETITIONS` accepts 1–30 samples.
The runner holds `~/.louppe-perf/measure.lock` during these measurements, waiting
for an existing owner. Compare both revisions on the same Mac and toolchain;
fixture setup and compilation are outside the timed regions.

`Tests/run_xmp_job_cost.sh` measures optimized production standalone XMP
publication (updating existing packets) and Export Move, including planning,
durable writes, journals and retirement cleanup. It uses disposable 1k/2k/4k
single-media families with existing canonical XMP, flat or 32 families per
subfolder. Each case gets a new process and holds the same measurement lock.
It reports complete-job time, census directory-entry visits, cancellation
latency during already-current publication, and initial/retained/peak process RSS.
The cancellation probe isolates ownership checks; it does not bound an in-flight
durable write. RSS includes
allocator/framework retention as well as live Swift objects. Move has no Stop
API; its cancellation metric is explicitly unavailable. Set
`LOUPPE_XMP_SIZES='4000'` to restrict a repeat to one size. Fixtures are removed
after each case. Release packaging excludes the census accounting seam.

## Disposable verification fixtures

Performance fixtures use `/private/tmp`. On 7 October 2026, a Documents control
acquired external `UF_TRACKED`/`UF_HIDDEN` flags without Louppe running. ctime
and scan visibility changed; bytes, inode, size, and mtime did not. Temporary
controls and twenty pairing repetitions stayed stable. Retain failure
checkpoints/identities and original-byte assertions; production replacement
checks and five-second waits remain unchanged. Actual volume/provider acceptance
uses separately selected disposable mounts.

## Native media header reads

`NativeMediaHeaderRead` runs every scan-time `AVURLAsset` header read (video
and standalone audio) for the scanner's synchronous workers and the Photos
original lane. AVFoundation's async `load` ignores task cancellation, so the
15-second timeout and a cancelled scan (Close, Rescan, another folder) stop
waiting within the 50 ms cancellation poll and call `cancelLoading()` on the
bridge's own concurrent release queue. Asset loads requested after it fail at
once; per-track loads don't, so the reader checks task cancellation before each.
A file open blocked in the kernel survives `cancelLoading()`, and the asset's
deallocation waits for it, so the bridge owns the asset and drops it on that
queue (finished reads too), never on a scan worker or the cooperative pool. A
read not released within one second is abandoned and counts in a global
ledger until the asset is gone; a timed-out or cancelled read's late result is
dropped. With four abandoned
reads, new header reads report metadata unavailable without opening the file
(recorded as a failed extraction, so the next scan retries). Normal files keep
the 1.14.0 results and timeout.

## Main-actor rule

`SessionStore` is `@MainActor`: it owns UI state, freezes mutable file metadata,
and applies results. Entry construction, encoding, and filesystem loops run
off-main. Snapshot reads, revision checks, and writes share a 512 MiB ceiling;
encoded excess fails before locks/writes without consuming Retry's sequence.
Lazy JPEG metadata verifies identity before/after I/O; scan cancellation covers
persistence reads and final identity checks.

- `SessionPersistence` serializes encoding, schema validation, newest-valid
  reads, typed sidecar/backup outcomes, and durable writes on one actor.
  `DurableFileIO` writes → flushes → atomically replaces → flushes the parent.
  Each session carries source-folder volume/inode/birth identity and SHA-256 of
  the exact sidecar bytes. Recheck both before replacement. Stable folder
  identity keys backups and the cross-process advisory lock pair (without, then
  with the folder's creation date); the pair spans sidecar/backup revision
  checks, replacement/fallback, and lineage update.
  Actor-assigned generations order copies; sequence numbers reject late older
  saves. Switching, rescan, and Close Session await a safe result before discard.
- A disconnected source saves only to its stable-identity backup under the same
  lock. Never recreate missing paths or accept replacements/ambiguous failures.
  Rename followed by sync failure establishes observed CAS lineage, but becomes
  durable only after a recovery directory flush under that lock or a fully
  synced backup. Otherwise retain dirty state and the retryable save sequence.
  Reconnect may adopt only the possible interrupted-commit revision marked by
  that access, never an older backup rollback.
- `SessionStore` compares live change generation with each successful request's
  captured generation. The opened scan is a safe generation-zero baseline.
  Quit awaits checkpoints, starts no I/O for durable state, and saves once if
  ratings are newer. Optional generation-zero repair failure does not block
  Quit; unsecured new changes do. Pairing reprojects files without discarding
  them. AppKit's asynchronous terminate-later reply allows retry/refusal, and
  the termination barrier rejects mutations after the final snapshot boundary.
- A save's start and end publish on `SaveActivity` (toolbar save text), not on
  the store, unless a save warning with Retry is showing; an unchanged warning
  publishes nothing.
- Saves use a 500 ms trailing delay and five-second maximum dirty age. While a
  write is slow, checkpoints coalesce into one replaceable newest request.
  Main-actor capture freezes metadata/identity; a detached task builds entries
  and reconciles missing files before actor encoding/writing. On 2026-09-28,
  100,000 files took 105 ms to capture and 123 ms to construct in background.
  Measure capture cost before considering a rating write-ahead log.
- `CleanUpWorker` takes immutable snapshots and a fresh `FileManager` in its
  detached task. It handles RAW+JPEG partial-failure rollback and reports rollback
  failures; `SessionStore` applies one batch.
- `XMPMetadataStore` alone owns XMPCore parsing and XMP read/merge/CAS/publication
  off-main. Standalone Metadata (XMP) preflight and publication each use exactly
  three long-lived tasks, one serial store each. Never create tasks per photo or
  retain complete packet batches. Plans retain exact paths, metadata snapshots,
  revisions, and SHA-256 fingerprints. Publication also carries selected and
  unselected stem-family scan identities, parent binding, and opened-folder
  authority. Revalidate them in preflight and immediately before commit.
  Fresh family censuses check actual recognized media before final packet
  publication, source retirement, and recovery cleanup. Each census streams
  names from a descriptor verified against the planned parent binding; a
  temporary path redirection cannot substitute another directory's listing.
  ASCII names are compared as bytes, and only possible matches are decoded and
  normalized; every entry is still listed.
  Nested-stem owners are checked for application packets actually being moved.
  Unknown members,
  unreadable entries, and unknown case sensitivity refuse ownership. An entry whose
  name isn't valid Unicode is skipped: it can't match a stem. New owners
  retain the source packet or restore its verified staged copy exclusively.
  A census is a fresh observation, not atomic exclusion of external directory
  changes. These risky XMP boundaries can inspect N directory entries for each
  of F families (O(N × F)); large flat XMP jobs can therefore be materially
  slower. The census retains matching members, not packet batches; ordinary
  Copy without XMP and already-staged Copy recovery keep their existing paths.
  One held parent descriptor owns temporary creation, rename, cleanup, and
  flush; check the flushed temporary's identity before its same-directory rename. Reads reject
  leaf symlinks/non-regular files, stop at 64 MiB, and retain raw bytes plus
  device/inode/time revision. Reparse one packet immediately before commit; post-confirmation
  changes become conflicts. Creates rename exclusively; updates compare live
  bytes/identity. Reparse committed bytes before success. Exact filesystem bytes
  own plans; packet-byte/revision CAS remains mandatory.
- XMP publication has one `SessionStore` generation/cancellation flag, separate
  from `activeFileOperation`. Ratings/navigation continue; other file mutations
  wait. Open/Close Folder, Rescan, and Quit cancel and await a between-file or
  completed atomic boundary. Apply late results only to the same scan/folder token.
- Welcome drive discovery uses one serial actor. Physical eligibility and Disk
  Arbitration UUID/path identity precede fresh capacity reads; a second DA lookup
  discards replacements during I/O. No filesystem identity reads, recursive scans,
  or per-volume tasks run before the folder picker. Discovery stops during review.
- `ImagePipeline` has separate bounded `OperationQueue`s: two full decodes
  (4096 px bound) and `min(4, cores/2)` thumbnail decodes (320 px). Same URL/size
  requests coalesce across foreground/prefetch; foreground joins promote utility
  work. Cancellation removes only that waiter; last-waiter retirement cancels
  queued work and rejects completion by operation identity. Executing blocks
  keep their lane until exit. Gallery publishes full pixels independently of
  its thumbnail stand-in, then retires an unneeded stand-in waiter. Its decode
  count, fitted detail and fitted scale publish on `GalleryActivity` (toolbar
  spinner, zoom pill), not on the store. For the same reason only the folder's
  toolbar item observes the status's width (`ToolbarStatusWidth`): kept as
  `SessionView` state, it redraws the whole session window a second time.
  `ViewModePicker` is `Equatable`: a step changes nothing in it, and drawing it
  again took 15 % of a held step's main-thread instructions.
  The other toolbar buttons, all but Clean Up, are a `ToolbarButton`, drawn again
  only when its `ToolbarButtonLook` changes. A button may show nothing that isn't
  in its look. Drawing them again took 13 % of a held step's instructions.
  The Browser and Folders switch (`ArchivePanePicker`) is `Equatable` too, and
  Info's stars, color, decision and histogram header are in a `DrawnOnce`, drawn
  again only when its look changes. A segmented picker also counts its clicks:
  a click moves the segment by itself, so one that is undone in the same turn
  would leave the wrong segment lit.
- The app scene must not observe the store: `SessionStoreOwner` keeps it and
  never publishes. A scene that follows it is updated on every step and mark,
  and draws the whole window a second time. Views and `Commands` observe the
  store themselves. `AppSceneTests` counts the scene's updates in the running app.
- The menus follow `SessionMenus`, not the store. It publishes once per turn, and
  only when `SessionMenuState` changed; when the menu bar opens, it publishes once
  for anything since. A new menu item adds what it shows to the state; only its
  action reads the store. A picker or toggle calls `noteClick()`.
  Building them on every step took 6 % of a held step's instructions.
- `HistogramPipeline` runs two 1,024-pixel photo decodes, coalesces requests,
  and retains 256 numeric results. Background operations use utility/low priority;
  Info uses user-initiated/high priority and promotes shared work without splitting
  the revision cache. Cancellation removes its waiter and cancels
  queued work when no waiter remains; finishing decodes cannot publish to removed
  requests. Videos, audio and unsupported files skip photo analysis.
  `RawHistogramPipeline` handles RAW primaries (Info waits 700 ms; background
  quality batches bypass presentation dwell): one utility
  `CIRAWFilter` decode, native scaling, and a final lazy bound keeping each
  extended-linear RGBA-float dimension near 1,024 pixels. Its 128-entry LRU
  retains numbers, never pixels. Same revisions coalesce; cancellation removes
  stale waiters/queued work. Unsupported/unknown decoders leave rendered analysis
  in place. `ClippingPreviewPipeline` shares the coalesced full preview and runs
  two transforms. Each waiter has its own cancellation identity. The last
  cancellation retires the request and releases its queued source image; queued
  blocks capture no pixels. Running transforms keep their lanes until worker
  exit. Completion matches operation identity before caching or resuming live
  waiters, so retired work cannot consume a renewed same-key request.
- Quality cues work with Info closed. One session scheduler prioritizes current/
  selected/rendered/nearby photos and walks the remaining session. The walk
  estimates clipping from the 320-pixel thumbnail (memory, then disk, else built
  through the shared thumbnail pipeline; RAW uses its embedded preview), and starts
  no Fit decode, 1,024-pixel decode or RAW render. A batch is up to 32 photos,
  two at a time. It starts once scrolling, stepping and visible decodes rest, or
  after 750 ms. It ends early when one of them begins again, when a photo comes
  into view, or when the shown photo is in it as an estimate. What it measured is
  published at once. Two photos always get through, so endless input slows the walk
  but can't stop it. The photo shown in Gallery, or
  the single photo inspected beside Info, is measured exactly once through the
  histogram pipelines; showing another photo cancels a request in flight. In
  Gallery a JPEG XL photo is measured only from the Fit preview Gallery has cached
  or is decoding; the cue starts no decode of its own there. Exact evidence is
  never replaced by an estimate. The walk measures one JPEG XL photo per batch.
  A thumbnail it builds is written under the Browser's disk-cache key, without
  admitting its pixels to thumbnail memory, so a later tile is a disk hit. A JPEG XL
  histogram shrinks the Fit on the GPU. Don't move the walk's decodes to
  `.background`: on a busy Mac it got 2 of 60 photos done in 40 s, and a tile that
  joins a running decode waits for it. While a
  clipping cue is on, evidence persists per opened folder in
  `quality-cue-evidence-v1/<folder key>.lqc` (exact path plus file identity,
  counts not verdicts; 256 folders, 64 MiB, oldest first): a reopen applies hits
  in 2,048-photo publications and measures only new or changed files. Cues off
  read and write nothing. Turning cues off retires a pending write; unsaved
  evidence stays in memory and is written once cues are on again. A folder
  reopened while its write is pending reuses the instance holding that evidence. It retains only revision/source/dimensions/sample
  and clipping counts per item; bins/bitmaps stay in the bounded workers above.
  Tile interest is capped at 64 IDs. Selection priority has a retained frontier;
  it does not repeatedly scan completed selections. Evidence publishes once per
  batch on `QualityCuePublication` (tile icons, Info cue rows, Filter coverage);
  checking state publishes nothing. The store publishes only when `applyFilter`
  changes a selected cue filter's visibility. Pause, file work, pairing, replacement and
  Close cancel pending work; revision/generation guards reject stale completion.
  RAW measurement uses Apple Default independently of presentation decoder, with
  explicit preview fallback. Analyzer/color/resolution configuration is included
  in cache keys. Threshold edits reuse counts without decoding. A cancelled
  scheduler keeps its task/lease through measurement exit; executing background
  histogram cancellation waits for worker completion. Explicit Pause survives
  automatic suspensions/preferences until Resume. Accepted filter matches flush
  before rest and on ordinary Pause. Between batches, rest is at least 100 ms and
  the preceding work duration; Low Power/serious thermal state uses three times
  that duration, critical seven times. Pending current/selection/uncovered-tile
  interest interrupts rest; covered interests and Select All cannot bypass every
  batch. System state is sampled per batch with no idle polling. Admission pacing
  is not a hard CPU/GPU/framework-memory cap. See the
  [resource review](Archive/2026-10-12/QUALITY_CUE_RESOURCES_2026-10-12.md).
- `VideoPlaybackController.clock` publishes the time 20 times a second. Only the
  timeline, the audio meters and the waveform observe it. The time and the slider
  are overlays on placeholders of their size, because a change in the row itself
  makes SwiftUI lay out the whole window.
- `AudioLevelPipeline` runs only for the selected playable video/audio after
  Info dwell or a Gallery waveform request. One utility `AVAssetReader` PCM
  task runs at a time; same revisions coalesce. Last-waiter cancellation stops
  the reader at a checked boundary, and its lane stays occupied until exit.
  Completion checks operation identity so abandoned work cannot consume/cache a
  renewed request; histogram lanes share this guard. The 64-entry LRU stores
  independent channel min/max/RMS envelopes and sample peaks, never samples or
  disk output. Use 20 bins/second, clamped to 256...6,000 per recording: stereo
  payload is about 144 KiB. The 768,000-envelope budget (roughly 9 MiB of
  three-float payload) evicts multichannel results sooner. Never mix channels
  for meters/waveforms. Multi-track files report analysis unavailable: the
  standalone reader cannot prove the player’s selected track, and paused player
  enabled-track state can lag media selection.
- `HighResolutionImagePipeline` retains five lazy oriented Core Image recipes, at
  100% those of the photo on screen, the next two, the one before and the third
  ahead (mirrored after a step back; a jump takes the next, the one before, then
  two more ahead). The third is prepared last and makes room first. Prefetch
  ranks this window before it starts, so older photos leave first and going to
  Fit and back finds the recipe. A photo behind two videos is prepared too. At
  40 MP a RAW recipe holds no pixels, a JPEG or HEIC about 60 MB, a JPEG XL
  120 MB and a TIFF 160 MB. Four recipes are kept whatever their size, a
  fifth only while all of them fit in 1 GB. RAW counts as nothing, JPEG and
  8-bit HEIC at 3 bytes a pixel, 10-bit HEIC at 4, other formats at 4, or 8 above
  8 bits, and any unknown depth at 8. Measured: 3 for a 4:4:4 JPEG; 3, 4 and 6
  for a 10-bit HEIC in 4:2:0, 4:2:2 (the most cameras write) and 4:4:4. Five
  61 MP JPEGs or 40 MP 10-bit HEICs fit, five 102 MP JPEGs don't. One that won't fit isn't decoded, and one that only its own recipe
  showed to be too large is decoded once.
  It runs two 1,024-source-pixel tile renders. Identical requests coalesce;
  stale generations cannot display. Request visible tiles plus one tile margin.
- Video first frames share thumbnail queues, caches, and coalescing.
  `AVAssetImageGenerator` runs asynchronously in background with exact zero-time
  tolerances; never generate frames from SwiftUI bodies or the main actor.
- `FolderScanner` completes discovery and global pairing before bounded metadata
  preparation. Up to 8 long-lived `DispatchQueue.concurrentPerform` workers claim
  deterministic result slots; completion order cannot alter physical membership
  or chronological ties. The synchronous `scan` wrapper uses the same stages.
  Workers poll the `@Sendable` `isCancelled` closure. `{ Task.isCancelled }` reads false on
  GCD threads, so `SessionStore.openFolder` bridges task cancellation through
  `CancelFlag` and `withTaskCancellationHandler`.
- Discovery is a bounded parallel name-first walk (`FolderScanner.DiscoveryWalk`,
  at most 8 GCD workers). `readdir` lists names; only folders and recognized
  media get one `lstat`, which also forms their identity. Volume facts come
  from one lookup per device. FileManager's enumerator fetched attributes for
  every entry; on FSKit exFAT that dominated opening. It stays as
  `legacyEnumeratorInventoryForTesting`, and equivalence tests require
  byte-identical URLs, IDs, facts, identities, folder order and pairing.
  Hidden and package rules match `.skipsHiddenFiles`/`.skipsPackageDescendants`:
  APFS/HFS+ mirror the Finder invisible bit into `UF_HIDDEN`; exFAT/FAT keep
  Finder info only in `._name`, so only entries with one ask `isHiddenKey`/
  `isPackageKey`; other filesystems ask for every entry. Do not drop these
  checks for speed. Only the calling thread polls `isCancelled` and reports
  progress (every 25 files); output order never depends on worker timing.
  Capture One `CaptureOne` folders holding only `Cache`/`Settings<digits>` and
  Lightroom `*.lrdata` folders are skipped (`isAppManagedCacheFolder`).
  Measured 30 October 2026 (optimized build, 17k media, 1,500 folders): cold
  FSKit exFAT image discovery 14.0–17.4 s → 2.6–2.8 s, opening worker
  16.5–16.7 s → 4.6–4.8 s; APFS 1.0–1.3 s → 0.16–0.28 s; the real exFAT
  archive warm 3.0–3.3 s → 0.31–0.42 s.
- Pairing computes each file's path, extension and IDs once, groups by index
  and builds the lightweight records in fixed slots on up to 8 workers.
  `legacyEnumeratorInventoryForTesting(usesLegacyPairing:)` keeps the previous
  code; equivalence tests require identical inventories. Measured 30 October
  2026 (optimized build): the real archive 0.41–0.44 s → 0.15–0.19 s. Most of
  the rest is `PhotoFile.init` (calendar day, date label, search folding),
  which contends on shared Foundation state and scales poorly across workers.

`SessionOpeningWorker` restores saved decisions and prepares facets, exact physical
pairs and the initial sort index before main-actor publication. Separate opening
stage metrics cover discovery, pairing, metadata, identity checks, persistence,
restoration, derived preparation and publication. Progress uses one coalesced slot
and one 100 ms publication task rather than a UI task per file batch.

After complete inventory, pairing, saved-decision restoration and preview identity
validation, a separate `OpeningSessionState` can mount read-only Gallery/Grid
inside the Ready `SessionView` (`OpeningSessionContent`), with the same toolbar,
Browser and Info layout. `SessionStore.items` remains empty and phase remains
scanning. Navigation and selection belong to the opening state; ratings, sort,
filter, file operations and saves wait for the final validated publication, and
their toolbar controls use the native disabled style. Info shows scan-time fields
only; `MetadataPanel` and its detail/histogram/audio reads mount at Ready. The
toolbar count reads the store's `openingProgress`, which changes at most once
per 100 ms. Inventory order stays fixed during metadata
work. Conflicts, migration confirmation and retained rescan filters suppress this
preview. Final publication transfers current/selected physical IDs and a separate
physical viewport anchor with its top offset. Consume the receipt only after native
restoration succeeds. Automatic preview positioning does not override the final
default sort's initial photo. Native user scroll receipts are distinct from
programmatic follow/layout; a manual viewport can survive without selecting a photo.
Each executing media read holds independent source access
through worker exit, including cancelled waiters. See the
[large-folder record](Archive/2026-10-22/LARGE_FOLDERS_2026-10-22.md).

`LouppeSpeedOpeningSessionViewTests` mounts the full `SessionView` (bridged toolbar,
Browser, Info) offscreen over a synthetic 1k/10k/100k opening and times each
500/5000-file metadata batch (`applyMetadata` + layout/display). It asserts the
collection projection and geometry generations stay unchanged. Optimized,
8 November 2026: about 9 ms of view work per batch regardless of folder size,
plus about 6 µs per accepted file; `readyItems` growth adds 20–100 ms rehash
spikes at 24,576/49,152/98,304 ready files.

Pinned opens first decode the existing bounded metadata snapshot and can publish
a provisional `OpeningSessionState` before discovery. No additional disk cache,
photo copies, saved badges or write authority are added. The toolbar status uses
the same small activity indicator as Ready, labeled Checking folder. Missing, invalid
or empty caches use the fresh-inventory preview above. Without a pinned cached
preview, a folder of at most 3,000 physical files whose primaries all hit the
metadata index skips that preview and its barrier (`previewSkipped` signpost event): its Ready follows
within a few hundred milliseconds, so a second mount costs more than it shows. Cached observations may
omit uncached files and include removed files until Ready. The full scan,
restoration and final barriers still run; navigation handoff rejects changed
physical revisions. One cached projection remains stable until Ready rather
than replacing it with another preview during opening.

Either preview opens on the remembered archive folder when its directory
identity still matches the folder memory (one memory read and one `lstat` per
candidate folder, about 20 ms for 17k cached items), so its pixels no longer
wait for Ready. `LouppeSpeedFolderFirstOpeningTests` measures this on a
disposable archive, one open per process right after a fresh attach; run it
with `run_speed_tests.sh` settings and its `LOUPPE_FOLDER_FIRST_*` variables.
15 December 2026, macOS 27.3 (26C60), optimized build, FSKit exFAT UDIF image, 16,848 JPEGs in 648 folders,
remembered folder last in date order, five interleaved rounds each (median,
range), open to first pixels of that folder: pinned with a warm index 4.01 s
(3.92–4.19) → 0.67 s (0.66–0.68), Ready unchanged at about 3.9 s; unpinned
with an empty index 11.9 s (5.6–12.7) → 5.8 s (3.0–6.8), Ready 10.8–11.9 s.

Ready's main-actor turn has two opening stages of its own: `readyHandoff`
(inside `mainPublication`) and `readyViewSwap`, from the end of publication to
the next main-queue turn, which covers SwiftUI's build and layout of Ready's
views. The same test records them with the largest polling gap. On 15 December
2026 (same image, warm and pinned, five rounds) that gap was 250–257 ms at
Ready, of which the view swap took 216–218 ms. Before the handoff and L10n
changes an APFS copy matched the exFAT figures.
The handoff checks only the current, the selection's files and the viewport
anchors against the validated scan, so it costs under 1 ms.

Gallery retains cancellation ownership for four unique neighboring full previews;
actual-size mode also retains source-recipe interest for them. Grid cancels full prefetch.
Changing the neighborhood removes only its waiters, preserving foreground joins
and occupied lanes until worker exit. Thumbnail cells keep valid same-revision
pixels after NSCache eviction. Optional disk writes coalesce keys and retain at
most 24 MiB/96 images including the active write; excess writes are skipped while
visible pixels remain available. A thumbnail whose tile scrolls away in the middle
of its decode is finished and kept. These bounds supplement the cache budgets below.

Unreadable subfolders fail visibly; incomplete traversal cannot become a saved
session. The one exception is a folder or media file whose name isn't valid Unicode, which
macOS can't open: it is left out and named on screen ([rules](DEVELOPMENT_DETAILS.md#session-persistence)). Keep filesystem loops and JSON encoding off `SessionStore`.

Opening identity passes (`SessionOpeningWorker`):

| Pass | When | Covers |
| --- | --- | --- |
| Discovery capture | always | baseline identity of every file and folder |
| Preview barrier | only when a fresh-inventory preview mounts | files, folders and the opened folder before read-only badges and pixels |
| Metadata miss bracket | per cache miss | identity after the admission wait and after the read: bytes read belong to the scanned file |
| Cache hit | — | no I/O; the entry is keyed by the discovery identity |
| Final barrier | always, after metadata, persistence read, restoration, derived preparation, pin position and folder memory | files, folders and the opened folder before save/mutation authority |

The opened folder is also checked before its sidecar is read. `prepareRead` decodes
the sidecar while discovery runs; the later `read` still reads and hashes sidecar and
backup itself and reuses that decode only for bytes with the same SHA-256. The early
decode is a child task of the opening: every exit cancels it and waits for it, so it
never outlives the opening's folder lease. Barrier passes
run on up to 8 workers over contiguous ranges (small inputs stay serial), poll
cancellation before every file and before an empty pass, stop at the first
mismatch and log only that one. Each pass uses a fresh
`FileOperationJournal.VolumeLookup`: one volume lookup per device number, so a
device number reused by another volume still fails. Folder checks use one
`lstat` each. The synchronous `FolderScanner.scan`/`prepareMetadata` path keeps
its own complete barrier after metadata. Measured 30 October 2026 (optimized
build, 17k files): one complete pass 0.22–0.24 s → 0.027–0.037 s on the real
archive; a warm opening ran about five such passes and now runs two (three
counting discovery): about two captures per file without a preview and three
with one. No test counts them.

`ShortJPEGHeader` reads the scan's fields from the camera's own Exif in a RAF, a
JPEG XL and a JPEG with XMP, because ImageIO reads far more of the file and parses
XMP and IPTC behind process-wide locks. `ShortRAWRead` does the same for NEF, ARW, CR2,
CR3 and DNG, from the makers whose files were compared with ImageIO's read (the list is
in the code). Anything unexpected takes the whole ImageIO read:

- The Exif lacks the make, camera, date, aperture, shutter or ISO, or stores one in an
  unusual form. ISO 65535 counts as unusual, because Exif has no room for more. A CR3 then
  has the real one in the recommended exposure index. So does a position that is present
  but incomplete; a camera without a fix writes a list without one, and that is fine.
- A JPEG or JPEG XL names no lens. A RAW may, because a lens without contacts leaves the
  tag out or fills it with zeros.
- A DNG repeats Exif's fields in its main list, as converters write it. A CR3 is cut
  short or has a box a single photo doesn't, such as a burst's.
- XMP names any field the scan keeps (date, make, camera, lens, exposure, ISO,
  position), unless it repeats Exif's date or lens. A camera's XMP usually holds a
  rating and passes.
- There is a second Exif block, an APP1 with any other signature (extended XMP,
  `/xap/1.1/`) unless it holds only zeros, UTF-16 or an entity declaration.
- A RAF isn't from a Fujifilm camera, has IPTC, or is cut short. A RAF or JPEG XL
  still on a camera takes the whole read too.

The short read keeps the camera's exact shutter value. ImageIO rounds some RAW
shutter times to 1/N with a whole N, so 5/9 s becomes 1/2 s. ImageIO gives no
`ISOSpeedRatings` for a CR3, so the whole read takes `RecommendedExposureIndex` there.

`RAWEngine.properties` makes the first ImageIO read of a RAW wait its turn. Apple's
RawCamera (1821.60.8) keeps a list of open files that two threads can change at once, and
then the app crashes. The entry is made inside that first read, which takes 3–5 ms, so
decoding stays outside. It usually goes when the image source is freed, which RawCamera
guards itself. Call this before anything else ImageIO does with a file that may be a RAW.
A read that waited 2 s goes ahead, so a drive that stopped answering can't hold up other
folders. On a drive that needs 50 ms or more per read, a few reads pass that way too. A
decode of the RAW itself (a small preview, `CIRAWFilter`) makes more entries that no lock
covers. The tile and Fit of a RAF take the turn from the preview's
own Exif and don't open the engine.

A JPEG with IPTC (most exports), or with Exif that is incomplete or unusual in the
first way above, goes through ImageIO from memory, without its XMP and IPTC blocks.
That counts only when Exif has one value each for date, camera, aperture, shutter and
ISO. ImageIO fills Exif's other gaps from XMP, or not, depending on the IPTC block. So
XMP must name no lens, make, fraction or offset that Exif lacks, every IPTC and XMP
date must name Exif's moment, and XMP that mentions GPS stays in the header. Otherwise
the JPEG takes the whole read, as does one with neither block, which has nothing to
leave out.

Fuji film simulation is a finite scan-time value on each physical file. Reuse
ImageIO metadata, then bound the read-only MakerNote/container fallback to 1 MiB,
256 JPEG markers and 1,024 IFD entries. Color FilmMode and monochrome Saturation
share one resolver. Existing scan/lazy-enrichment revision checks remain in force;
Info, search, filter changes and cached facet counts do not trigger another Fuji
read. A paired item's primary file remains authoritative; hidden JPEG metadata
is loaded only through the existing Separate projection path. A primary
without a location takes its hidden JPEG's from the metadata index, if it is there.

## Apple Photos selections

Photos queries retain lazy fetch results. Opening prepares complete lightweight
membership off-main, with cancellation between records and coalesced progress;
there is no user-facing batch limit. The provider retains the fetch result and
an asset-ID/index map, rather than every PHAsset. Initial Photo/Video labels
avoid querying every resource for filenames/codecs. Explicit original access
resolves the actual primary filename/type. Mounting membership performs no image,
original, EXIF or fingerprint read. See [the acceptance list](PHOTOS_LAZY_REVIEW.md).

`PhotosMediaSession` bounds image work to four executing requests plus 64
pending waiters, viewport-sized thumbnails capped at 1,024 pixels (384 for
small tiles) / 2,048-pixel Gallery previews,
and a strict 96 MiB pixel LRU. Realized thumbnail views drop retained pixels on
disappearance. PhotoKit may return larger pixels; the adapter normalizes them
before cache admission. A local-only preheat window holds at most eight
thumbnail requests. PhotoKit's private internal cache has no public byte-limit
API; these bounds constrain Louppe's pixels, requests and preheat membership.

Originals stream only when a photo is zoomed, a video is played or Copy runs, with one original
lane, eight pending original waiters and the unchanged 5 GB aggregate staging
budget, including held renderer leases. Copy requests/copies/releases one
asset before the next; it never stages the whole export. Explicit video-original
acquisition reuses the bounded 15-second metadata scanner off-main, retaining
its original lane and staged file until the worker exits. The media actor stays
available for stop/consent; cancellation rejects late metadata and cleans staging
after worker exit. Retirement awaits all original requests before unpinning or
deleting a batch; standalone Stop does not wait for their workers.
Opening membership performs no AVAsset reads. One iCloud permission covers
pictures and originals (Settings → Permissions); updates target the captured active
media actor and latest revision. Giving the permission retries only the open item.
Queued images and originals read current permission at provider admission,
including after original-filename lookup; admitted work keeps its snapshot.
Original download progress coalesces into a slot sampled every 100 ms. Images
and originals receive actual PhotoKit cancellation; late callbacks cannot
publish to retired views/batches. Failures do not mount partial inventories.

Decisions remain independent of cache identity and bounded to 64 MiB on disk.
The decision actor reads/merges under a finite file lock and durably replaces
the JSON document. Only the selected membership's decisions join UI state. Folder
fingerprints and original-only quality/exact/similarity sweeps are skipped.
Cache media retires after saving outgoing decisions; marked startup leftovers
are pruned at the next preparation. Failed cleanup keeps its staging bytes
charged until batch retirement; disk failures remain actionable. Removal/pruning
retain whole journal-referenced batches under the existing Operations lock,
reading one plan at a time with the existing 512 MiB encoded-plan ceiling.
Cleanup releases and revalidates between chunks of at most 64 removals.
Each chunk traverses to its next removable entry without a time cutoff, so a
slow traversal cannot cause repeated zero-progress restarts. Pending same-process
command workers get priority and wait only off-main for the current chunk; cleanup never waits for a command. Uncertain
journals or lock contention defer the remainder to ordinary pruning. Candidate/reference
metadata is proportional to candidate batches. The 5,000,000,000-byte staging
ceiling applies per media session; unresolved journals (especially indefinitely
corrupt or locked storage) can retain batches across reviews, without a global
retained-byte or folder bound. Ordinary cleanup reclaims them after retirement.
Failed payload cleanup retains the root marker for a later pruning pass. The
bound cache root opens without directory-read permission on its ancestors.

Explicit **Add to Album** uses serial metadata-only PhotoKit transactions of
at most 200 assets, with fresh exact-ID/capability checks and callback-following
verification. It requests no media or resources. SessionStore saves first and
holds the shared operation gate until verification/cancellation settles, pausing
analysis and conflicting operations. Scope/ID/result storage is O(selected items);
selected native PHAsset materialization is limited to one batch. Progress uses
one replaceable value sampled at 100 ms. Album/folder options prepare off-main
once per hierarchy revision, with cached UI arrays/ID lookups, at most 50,000
collections and 8 MiB of derived paths. Native Picker realization at extreme
collection counts is unmeasured. See [acceptance](Archive/2026-10-25/PHOTOS_ORGANIZATION_2026-10-25.md).

## Portable saved decisions

One serial utility actor hashes full file contents in 1 MiB chunks. Only reviewed
files lacking a proof or unresolved entries with a comparable old proof need
content reads. Unrated folders and older conflicts without fingerprints perform
zero extra content reads before their stars and color are carried over; the
fingerprint follows afterward. Same-name conflicts are prioritized. Yes and No
return only to the same file, identical contents, or a photo rewritten in place
with its own modification date. No sampled or visual hash restores anything.

A held descriptor, regular-file type, device/inode, byte count, before/after stat,
and final path identity reject replacements and symlinks. Cancellation is checked
per chunk. Each task holds an independent folder-access lease until worker exit;
scan/generation and live-state checks reject late results. File operations,
folder transitions and Quit preparation pause checking. The serial actor prevents
canceled/restarted hash reads and identity-only checks from overlapping. Snapshot construction remains
off-main and carries old decisions separately from current files at reused paths.

Use the existing physical-file index and incremental rating/star/color tallies
on restoration; do not rebuild all derived metadata per recovered file. History
targets and candidate records are indexed once per structural generation. Unique
physical originals follow renames without a preliminary full-content read;
copies still require same-path content proof or explicit confirmation. Subsequent
fingerprint scheduling queues only touched physical IDs rather than flattening,
sorting and walking the whole folder on every decision. Starting a check orders
the pending IDs by precomputed keys (recovery history first, then exact ID);
never hash or move whole files in the comparator, which took 2.7 s for 200k files
(`run_performance_checks.sh` times it against a plain ID sort). Up to 512 pending
IDs are ordered and admitted in the starting turn. A larger cohort (Select All,
Resume) owns the content task at once and shows progress with Pause over the
cohort size: a detached planner orders a copy of the pending set. After one
background admission for the whole cohort (a deferral per turn stalled it under
sustained scrolling), the main actor checks live eligibility 512 IDs per turn,
yielding between turns and rechecking generation, scan and operation gates after
every suspension, and publishes the exact admitted total before the first proof.
Each file is checked again just before its proof, so Undo after admission skips
queued files; skipped files count toward the total. Ineligible IDs leave the
pending set; IDs marked meanwhile stay pending for the next pass. The Ready-session 100k
single-decision check measured 0.3 ms on 12 October 2026. Refresh
only affected sort/filter projections, preserving the current photo. Reuse the
existing save debounce/deadline. Fingerprint-only checkpoints do not advance the
user-change generation, so already saved decisions continue to read Saved.
Fingerprint progress publishes only while recovery records exist. A fingerprint
proven after a first rating rides the next save captured within 5 seconds
(`contentCheckpointDelay`); otherwise it schedules its own save after that wait.
Close, Open, Rescan, Quit and file operations flush a waiting fingerprint even
when decisions are already durable; that optional write can make them wait on
slow storage, but its failure never blocks them.

## Nested session merge

Discovery only compares hidden names against the sidecar name; folders with
no nested sidecar and no covering grant add no reads (0.1 ms for 100,000
files). Each nested sidecar costs one bounded read; JSON decoding dominates,
so batches of up to 32 descendant or ancestor sidecars, each added as it is
read (flushed before 64 MiB of raw bytes; an oversized valid sidecar goes
alone), decode on four workers, each folding its
document into a sparse per-file reducer as soon as it is decoded. More
workers added lock contention, not speed. Opening metrics record it as its
own `nestedSessionMerge` stage; resolving the pin and carried recent
bookmarks that record the opened folder's volume (silently, never mounting;
other volumes are filtered from the bookmark bytes without I/O) is part of it. On 18 November 2026 (optimized
harness), 100,000 files fully covered by 2,000 nested sidecars merged in
0.97 s; the cost recurs on each open while those sidecars exist.

## Shared review-metadata storage

Copying `@Published [PhotoItem]` for F/D cost 20.5 ms at 100,000 items.
Each physical `PhotoFile` now shares one small locked store for decisions,
stars, colors, and change dates. Complete snapshots keep projection, filtering,
persistence, and Export from mixing fields read at different moments.
`SessionStore` sends one `objectWillChange`, mutates touched files/pairs, and
updates tallies without replacing `items`; the same check takes about 0.2 ms.

Value copies intentionally share physical-file metadata, preserving independent
RAW/JPEG decisions and coherent detached reads. Keep mutable fields out of the
large value array. Clear All mutates small records once and publishes once:
O(N), while single-photo culling is O(1). Rating, clear-all, batch, pairing,
persistence, and undo checks cover this boundary.

`SessionStore` caches the multi-selection scan-metadata summary. Every `items`
or `selectedIndices` assignment invalidates it, including same-index replacement;
ratings, stars, colors, playback, and unrelated publications do not. One pass
builds it without copying a photo's record.

The decision, stars and color a multi-selection shares are read together, once,
in a pass that stops when all three are mixed. Assigning `items` or
`selectedIndices` clears them, and so does `publishMetadataMutation`. Marks live
outside `items`, so code that changes one on a published photo must call
`publishMetadataMutation` in the same main-actor turn. `reviewStateRevision` is
not the signal: a filter change advances it too.

## Browser and Grid tiles

An item's tile is one AppKit view, `MediaTileView`: a layer for the picture, one
for each badge, one for the caption, and a pointer surface that is the view
itself. Grid adds a button for the decision. A hosted SwiftUI tile cost 2 to 3
times as much per view switch and scroll. Only Play's glass, a playing video and
an Apple Photos picture are hosted (`MediaTilePart`), made for one photo and
dropped with it.

- The collection watches the store, `qualityCuePublication` and
  `PlayStatePublication`. After a publication every realized tile reads its
  `MediaTileState` and cues, and draws only when they differ: a step draws two
  tiles, a mark one. A tile shows nothing of the store that isn't in one of the
  two.
- Badges, and the drawings for audio, text and unsupported files, are SwiftUI
  views. `MediaTilePictures` has SwiftUI draw each once, and every tile shows
  copies of the layers it made; symbols and text in them become pictures.
  SwiftUI rounds the parts of a badge to pixels where it lands, so a drawing
  belongs to one quarter-pixel position. A new appearance, accent, contrast,
  scale or language starts a new set. A set is emptied when it passes 16 MB.
- The collection keeps the settings it drew for as plain values (`Settings`).
  All copies of an `EnvironmentValues` share one cache, so reading a stored one
  before the new one hides every change.
- A tile takes its next photo in place. A press, keyboard focus and VoiceOver
  elements end with the photo (`endPhoto`); the thumbnail's load and the hosted
  parts end with its revision (`endPicture`). New state that belongs to one photo
  needs the same. `TileRebindTests` checks it. `MediaTileStateTests` compares a
  kept tile's pixels and accessibility with a fresh one after a change to each
  input and after random changes.
- `MediaTileMenu` and `MediaTileElement` are made when asked for, for the photo
  shown, and never move to another.

`PublicationTurnTests` counts store publication turns per action
(`publicationTurnsForTesting`): a Gallery step is one.

Pointer, keyboard,
Clear All, and undo must redraw controls without replacing `items`. Photo/rating
clicks suppress the next follow-scroll because the tile is already under the
pointer; keyboard and structural changes still follow stable media IDs.

Only realized cells subscribe. Their bodies use bounds checks/cache hits;
multiple same-turn publications coalesce.

## Text previews

`TextPreviewLoader` serializes reads/Markdown parsing off-main. Only the current
Gallery document loads, after 40 ms dwell; Browser/Grid show a glyph without
reading. Cap reads at 1 MiB, reject non-regular files, and check scan identity
before/after I/O. Decode UTF-8 or BOM-marked UTF-16/32 explicitly. Cancellation
and content revision reject late results. Keep only the current bounded native
text layout; no text cache or remote fetch.

## Remembered archives and interaction admission

`ForegroundWorkCoordinator` shares interaction/visible-demand hints across media,
metadata, quality checks, fingerprints, optional disk writes and trailing autosave.
Its single timer holds at most 128 admissions; cancellation retires each waiter.
A 180 ms quiet window yields to navigation, with a fixed 750 ms per-wait deadline
for eventual progress. Folder opening's metadata stage keeps two workers outside
admission (`admissionFloor`), so a cold scan advances while the user browses; the
other workers, and every worker of pinned-folder preparation, wait before claiming
a miss. Cache hits never wait. Overflow bypasses the hint while existing queues retain
resource bounds. Required save deadlines, transitions and Quit bypass admission.
Executing native decodes keep their lanes/access through exit and cannot be
preempted. This is pacing, not a hard CPU/storage cap.

`ArchiveMetadataIndex` adds rebuildable scan observations to existing v6 thumbnail
reuse. Exact percent-encoded paths, fresh physical identities/revisions, extractor
schema, time zone and OS interpretation context own hits. The context uses the
numeric OS version and build (`kern.osversion`), not the localized version
string. A snapshot whose context has another layout is not reused; the opening
rebuilds it. When only the OS version or build differs (schema, time zone and file
identities still match), the opening reuses the snapshot and reaches Ready warm.
After Ready a cancellable job, behind foreground admission, rereads each reused
entry once, then stores the snapshot under the new context. When only locations
changed, the open session gets
those alone: one copy of the item array and a new map, no sort, index, facet or
folder-tree rebuild, and Grouped Review, selection and scrolling go on. Other
changes refresh dates, order and filters, keeping revision-matching cue evidence,
the Browser and Grid position, and exact and similar groups; bursts are grouped
again from the new dates. A file changed during the recheck is left out
(a miss next time); a replaced folder or root rejects the job. Close, another
opening and Quit stop it; it never writes originals or sidecars or changes
decisions. Discovery builds each primary file it finds in the index with that
metadata at once; a complete hit skips the metadata pass (an OS recheck keeps the
bare files, whose own dates it needs). Opening metrics record the snapshot reason (`hit`, `none`, `schema`,
`zone`, `osBuild`, `identity`) and per-reason miss counts. On UUID volumes, the
UUID replaces the device number (`st_dev`) and mount root in the folder key and
entry match. A remount with a new device number or at `/Volumes/<name> 1` still
hits; paths are rebased from the snapshot's recorded folder path. UUID-less
volumes keep requiring the exact path, mount root and device. Inode, birth, size,
mtime and ctime must still match exactly. Decisions, recovery,
fingerprints and save lineage are excluded. Fresh complete discovery/pairing and
all validation barriers still run. Renames/replacements conservatively reread;
missing/corrupt/oversized/unsupported caches rebuild. Snapshots are binary v2
(`archive-metadata-v2/<pin key>-<folder key>.lmi`): path-sorted front-coded paths,
one volume/string/Double table, delta-coded inodes and times, and a trailing
SHA-256. Reads stay bounded on an `O_NOFOLLOW` descriptor; writes stay atomic.
Snapshots cap at 250k entries/32 MiB (about 50–60 B per entry).
Uncached excess files still complete normally.
Maintenance runs only after a snapshot write: unpinned snapshots keep 256 folders,
oldest first; all snapshots share 256 MiB, evicting unpinned first and the oldest
pin only when pins alone exceed it. `PinnedFoldersStore` publishes the pinned set
(in memory, plus an async `pinned-folders` list for later launches); opening adds
no I/O for it. XCTest/`LOUPPE_TESTING` hosts use a disposable per-process cache root.
Extraction failures/timeouts are not reusable negative observations; extractor
context 2 invalidates earlier failed entries. Cache hits do no source I/O; the
final barrier rejects a file replaced after discovery. The worker returns a
`SessionOpeningMetadataCommit`; after Ready, `SessionStore` runs it as one
detached utility task at a time, holding its own folder lease. At most one more
waits; a newer opening replaces it and releases its lease and inventory. It
compares, encodes and writes only a changed snapshot. Its entries carry the
identities the final barrier verified, so a file replaced later never hits them
and is reread on the next opening; no source barrier follows. An unchanged
commit only refreshes the snapshot's date when it is older than 24 hours (no
encode, no maintenance), so folders in use age out last. Close never waits
for it; Quit cancels the running commit and drops the waiting one. Cache failure
cannot fail source opening. Warm unchanged snapshots skip encoding and I/O.

Recent folders resolve off the main thread at launch. The store waits at most
100 ms for them, so the first window normally has the list. Each folder resolves on
its own: one on a sleeping drive or a server that doesn't answer joins the others
later, in its stored place, and Welcome keeps space for it. A folder opened
meanwhile is stored at once ahead of the stored ones, and a late result only
updates an entry that hasn't changed since it was read. A folder that can't be
reached stays stored but hidden, within the limit of eight, and is looked for again
when a volume mounts or is renamed, once more if a lookup was running then. Ejecting
a drive hides its folders by path, without disk access.

Pin positions and folder memory load after the worker returns, so the worker leaves
the final file, folder and root barrier to `SessionStore` (`finalBarrier`), which
runs it once, after those reads and immediately before publication (about 30 ms warm
for 17k files). Other callers of the worker get its own barrier.
Discovery fails visibly when an entry of unknown type cannot be inspected; only
a vanished unrecognized name is skipped, and one that isn't valid Unicode is left out
and named. Directory listings poll cancellation
every 32 entries, including the root's. Binary snapshot tables are bounded by
what the entry cap can reference before any allocation.

Pinned-folder preparation (`PinnedFolderPreparation`) runs the same discovery
with 3 utility-QoS workers, loads the index and reads metadata only for misses,
through the opening's extractor, miss bracket and foreground admission, with 2
workers in batches of 32. It reads at most 2,000 files or for 60 s per job,
checking the deadline before each file (an interrupted batch is discarded); the
next job or open reads the rest. A changed snapshot is committed only after a
complete file, folder and root identity barrier; an unchanged one needs neither.
Any snapshot commit is skipped when the file changed since its producer read it,
so a stale post-Ready commit cannot replace newer preparation results (or the
reverse). Bookmark resolution and identity checks run outside the pin actor, here
and in the pin list's own refresh, so a stalled volume never delays another pin's
open, position read or status. The list checks each pin on its own and shows each
result at once; a pin whose check still runs is checked once more afterwards, so it
holds at most one of the list's threads.
Low Power Mode stops after the index check. A serious or critical thermal state,
sampled before each stage and batch, postpones the job by 2 minutes; one timer
retries every postponed pin. No inventory or results outlive the job. Thumbnails are not warmed: their disk
cache is off the source volume, and Grid order depends on the sidecar.
On a 2 GB exFAT (FSKit) UDIF image with 17,000 files in 648 folders, an open
after a fresh attach took 2.83–3.00 s; preparing after attach took 3.0–3.5 s,
and the open after it took 0.99–1.12 s, the same as a warm open (0.97–0.98 s).

Opening observations coalesce in one per-generation buffer and publish at 100 ms.
The inventory/order/geometry remain immutable while a separate ready-details overlay
accepts exact matching membership, revisions and restored decisions. A locked current
interest promotes the next unclaimed metadata slot after already-running units.
Only the final prepared session owns ratings, save and mutation capabilities.
See [archive acceptance](Archive/2026-10-25/ARCHIVES_2026-10-25.md) for current evidence and limits.

## Archive folder navigation

The discovery walk retains real empty directories and exact encoded IDs,
then validates stable directory identity alongside the physical inventory. It
never descends symlinks, packages or skipped app cache folders. The reference
enumerator still never calls `skipDescendants` for already-skipped entries: its
flag can otherwise suppress the following sibling's subtree (regression-tested).

Opening prepares the directory tree, counts and DFS subtree ranges off-main.
Postings scale with physical parent memberships, not items × ancestor depth. LCA
subtraction deduplicates cross-folder pairs in ancestor counts. Sort positions are
prepared once per sort. Folder queries read only their postings and order candidates
by those ranks; they never walk the whole archive to filter a small folder. Root
All Media retains the existing complete projection. Structural updates rebuild the
projection; ordinary decisions, selection and view updates do not rebuild the tree.

The native outline reloads only for an index generation, and reuses realized cells.
Unchanged representable updates skip expansion work (shared-storage set check).
Expand/Collapse All use one recursive native call and Option-click disclosure
reports one final set: 10k folders expand in about 0.6 s and collapse in 0.25 s
in an unoptimized hidden-window test, versus 12.9 s and 10,001 store publications
before. Next Folder with Unmarked Items' direct Yes/No counts are built lazily once per
index generation in O(items × parent folders), then each changed decision updates
only its own parent folders; decisions never reload outline rows. Next/previous/unmarked-items folder
targets are cached per index, selection and progress revision, because SwiftUI
evaluates menu enablement on every publication.
Only the active scope retains indexed decision snapshots. Scope/structure changes
build its counts once; rating/undo/recovery updates visit only changed physical
IDs, deduplicating paired components through the existing file-to-item map.
Toolbar Yes/No totals and both Clear commands' enablement are constant-time
(global tallies at All Media; scoped decision snapshots and a scoped
stars-or-label set otherwise). Clear Stars and Labels counts its confirmation
only on request, then clears in one pass with one Undo step, publication and save. Current/viewport changes
schedule a coalesced capture rather than rebuilding bounded UI memory per input.
Position restoration checks at most three physical IDs through existing maps rather
than scanning all files. Bounded UI memory coalesces writes at 500 ms; Close/Open/
Quit take a finite checkpoint independently of decision durability. See
[implementation evidence](Archive/2026-10-29/ARCHIVE_FOLDER_NAVIGATION_2026-10-29.md).

## Image cache budgets

| Cache | Limit |
|---|---|
| Thumbnails | 1,200 objects; 256 MiB decoded |
| Full previews | 8 objects; 384 MiB decoded, a hard limit (`FitPreviewCache`); see below |
| Clipping previews | 2 objects; 128 MiB decoded |
| Focus peaking layers | 2 objects; 128 MiB decoded; computed from the decoded Fit preview, resampled to the displayed size, on one lane; emptied when peaking turns off |
| Histograms | 256 numeric results; temporary 1,024-pixel previews. JPEG XL measures the cached or decoding Fit preview, else a temporary uncached 4,096-pixel decode (Info, and the cue in Grid), reduced to 1,024 |
| RAW histograms | 128 numeric results; temporary extended-linear RGBA-float bitmap near 1,024 pixels on longest side |
| Actual-size tiles | 128 MiB total; 1,024 × 1,024 source-pixel tiles, normal, clipping and focus-peaking variants; RAW recipes retain no pixels; other recipes do, see above |
| Disk thumbnails | 512 MiB; 90-day age; utility pass at most daily after launch delay, plus live passes after 64 MiB of writes before the total is known, then when known total + writes exceed 512 MiB; evicts to 448 MiB; one pass at a time; undeleted files stay counted and fail the pass; live retries after failed passes wait 1, 2, 4, then 8 intervals of writes until one succeeds; test hosts use a disposable root and prune only with injected limits |
| Archive metadata snapshots | 250k entries/32 MiB each; 256 unpinned folders; 256 MiB total, pins evicted last |

Decoded cost is `bytesPerRow × height`. Return thumbnails before JPEG
encoding/writing. Preserve the undersized embedded-preview fallback in
`ImagePipeline.decodeImage` to avoid pixelation. Production scan identities
reject identity-less v4/v3 pixels; timestamps cannot prove inode ownership.
Disk v6 keys let a volume UUID replace the device number and mount root;
UUID-less volumes keep both. The byte-exact path component remains, so a mount
at `/Volumes/<name> 1` still regenerates thumbnails. On a v6 miss, the exact v5
key for the current identity is renamed to v6 without decoding or re-encoding;
v5 entries written under another device number are not found and regenerate
once. Cold migration runs on bounded decode queues without blocking Grid's first
frame. Identity-less legacy/synthetic items may read byte-exact v4, or v3 for
unambiguous ASCII paths, only when cache time is at least the captured source
time. Atomically promote validated results. Replace corrupt v6 entries after
fresh source decode; replacements never inherit old pixels, even for slow RAW.

A Nikon RAW's tile, clipping estimate and Info histogram come from the smallest
JPEG in the file that covers the request (usually 1,620 pixels), found by
`CameraFileLayout.nikonPreviews`. ImageIO finds such pictures through the system's
RAW engine, several times slower. It still reads the file itself when a camera on
a cable sent only part of it, when the photo isn't sRGB, or when no JPEG is
complete, large enough and within 2% of the photo's shape.

| Deferred work | Dwell |
|---|---|
| Neighbour prefetch | 60 ms debounce |
| Full/clipping view decode, focus peaking | 40 ms; memory hits remain immediate. The full preview and its thumbnail stand-in are requested at once when the previous preview change was 150 ms or more ago; clipping, and the thumbnail of a JPEG XL photo, keep 40 ms. A JPEG XL photo with no thumbnail in memory or on disk shows its header's preview meanwhile, requested at once, during key repeat too |
| 100% recipe for the current Fit photo | 500 ms after the full preview mounts, then admitted as neighbour work; JPEG XL only after 100% has shown a JPEG XL photo in this process |
| Secondary Info EXIF/histogram | 80 ms; EXIF reads use one lane, and a retired waiter never starts a read; a JPEG XL histogram waits for a Fit that is decoding and never starts one |
| RAW histogram in Info | 700 ms; separate utility lane; background quality requests have no dwell |

Fit previews (Fast mode, not RAW renders) are sized per format; only formats
with a measured gain leave the 4,096-pixel request. JPEGs larger than 4,096
pixels request the smallest decoder scale (1/8, 1/4, 1/2) that covers the photo
fitted to the largest active display in backing pixels and a 3,840-pixel
long-edge floor for custom zoom, else native size up to 4,608 pixels, else 4,096.
Embedded previews must also meet the old 90% of 4,096 threshold, capped by the
source size. RAF camera previews (about 4,416 pixels) return
unresampled up to 4,608; a smaller preview still fails the undersized check and
falls back to a 4,096-pixel decode. HEIC, JPEG XL, NEF, TIFF and the rest keep
4,096. The display size is the size tier in JPEG keys, so window resizes never
change keys; display-tier changes publish to the current view and reload it.
Load identities, loaded-state checks and completions include the sizing tier.
While the new tier loads, the preceding full preview remains a stand-in only
for matching content, mode and decoder. Custom zoom below 100% shows the
same preview, as before.

Ordinary JPEGs, and the camera's JPEG in a RAF or NEF, go through `JPEGDecoder`:
VideoToolbox hands them to the Mac's JPEG decoder, which answers in YUV, and one GPU
pass shrinks, turns and converts them into the surface the window shows. ImageIO uses
the same decoder but shrinks and reorders on the CPU, at about ten times the work.
The decoder paints gray and RGB-coded files in wrong colors and reports no error, so
`JPEGDecoder.Frame` lists the headers whose results were compared: baseline, 8 bits,
YCbCr, one scan, 4:2:0, 4:2:2 or 4:4:4. Everything else, every error, and a Mac
without the decoder or unified memory takes the ImageIO paths below. The color space
always comes from ImageIO, and a RAF set to Adobe RGB stays with it. The process's
first decode takes 0.1 to 0.4 s, so `warmUp` runs beside the first photos, which
ImageIO decodes. Each photo gets its own session: a kept one would save 3 ms but hold
up to 60 MB, and could go stale.

The decoder halves color in both directions, whatever output format is asked for. So
a 4:4:4 photo shown at more than half its size goes to ImageIO. A 4:2:2 photo stays:
it loses half its color detail from top to bottom, which costs 4 to 5 levels of 255
on a chart of thin saturated lines and text. The 46 real photos compared came out at
most 0.12 worse, and most came out better.
Tiles use `JPEGDecoder` from 400 KB up: ImageIO decodes a smaller file at 1/8 size sooner.
It also keeps phone photos, whose Exif block holds a picture as large as a tile.

Otherwise a JPEG that ends at 4,096, and the full-size JPEG in a Nikon RAW, decodes at
its own size and shrinks on the GPU (`shrunkFit`), because ImageIO shrinks on one core
for longer than it decodes. Size and color space match ImageIO's. ImageIO keeps
photos from 8,192 pixels up, which it halves while decoding, as well as mirrored,
gray and CMYK photos and Macs without unified memory. HEIC got slower this way.
The decode asks for a thumbnail of the photo's own size, which the GPU reads in
place. A plain decode is 30 ms faster, but its pixels come as a heap copy, and the
process keeps 130 to 350 MB of heap after freeing it.
A decode holds the photo at its own size twice for a moment (93 MiB each at 24
megapixels). The GPU works in eight strips, because its scaler's working copy
is larger than the photo and outlives the decode by up to a second.

Every Fit decode, RAW renders included, ends in an IOSurface-backed BGRA buffer
in the photo's own color space, which the window server matches to the display.
The decode lane copies it there (12-20 ms) unless the GPU wrote it there. Any
other bitmap makes Core Animation convert it on the CPU at first show while the main thread waits. Never convert
to the display's space: histogram, clipping and peaking read these pixels. Gray,
transparent and more than 8-bit images keep the decoded bitmap.

The Fit zoom readout and pinch hand-off read oriented pixel dimensions from
ImageIO headers (one serial header lane, revision-checked, 1,024 cached sizes).
NEF and RAF headers matched `CIRAWFilter` extents, including rotated files;
other RAW formats still build the recipe. A JPEG XL recipe decodes and holds the
whole image, so Fit builds one only after the dwell above, and only once 100%
has been used on a JPEG XL photo; the first such zoom builds it (about 0.2 s,
once per process).

`FitPreviewCache` replaces `NSCache`, which after a jump kept old photos and
dropped the ones just decoded. The photo used longest ago leaves first. Prefetch
marks its window as used, the photo on screen last, before it starts and after
each neighbour. If the window alone exceeds the limit (five near-square photos
over 77 MiB each), a far neighbour makes room, not the photo on screen or the
next one. A memory-pressure warning leaves only the photo used last, normally
the one on screen.

Closing to Welcome frees the previews, the 100% recipes and the tiles, and a
preview or recipe that ends later stays out of the cache unless it is asked for
again. Switching straight to another
folder or to Photos frees nothing: the old photos leave as new ones need room.

Neighbour prefetch follows the direction of travel ([+1, +2, +3, −1], mirrored
after a single step back; a mark faces forward again; a jump has no direction
and takes [+1, −1, +2, +3]) and decodes one
photo at a time: first the current photo (joining or starting its preview before
the view's 40 ms debounce ends, so no neighbour races ahead of it; on an
isolated step the request comes first and the window joins it), then the
nearest uncached neighbour, which waits only for visible full-preview decodes
(750 ms escape), then the rest after shared background admission. In a run of
steps (under 150 ms apart) of photos that decode at a reduced size, the next
two not yet in memory after the first are submitted with it, in no fixed order: a
photo that waits for the one before it is never sharp when a decode takes longer
than a step. Unpromoted
neighbour work holds at most one of the two full-decode lanes and one of the two
100% lanes; further admitted work parks until that lane's worker exits. A
visible request promotes a queued or running neighbour, which then frees the
neighbour lane. Navigation, zoom, filter and sort changes hand the old window
over: the new window cancels it only after joining the current photo's decode,
so a running neighbour's result is not discarded and decoded again (a mark that
hides its photo moves onto that neighbour). View, decoder and folder changes and
Close cancel at once.

An isolated step to a photo that isn't decoded asks for its Fit preview at the
press (`SessionStore.requestStep`), not after the redraw, 17 to 54 ms later. The
view and the window join that decode, so its size, RAW mode, decoder and priority
must be the view's. The size depends on the largest display only, never on the
window, Browser or Info. Key repeat, 100%, Grid, videos, opening, entering a
folder, a mark that moves on, Undo, Photos reviews, and a filter or sort that
moves the photo leave the request to the view.
It ends with the decode, at the next step, or when another file takes the
photo's place; a filter or zoom change that keeps the photo keeps it.

The camera's small Exif preview (usually 160 × 120) stands in for a JPEG XL
photo that has no thumbnail yet. `JPEGXLHeaderPreview` reads the box headers,
the start of the codestream and the Exif box (plain or Brotli, at most 256 KB)
on its own serial queue and never decodes the photo. A photo left before its
turn is not read and gives its folder access back at once, so holding an arrow
on a sleeping drive leaves one running read and the photo on screen. Each step
reads ahead the previews of the next two photos in the direction of travel
(after a jump, the next and the one before), one at a time and after the photo
on screen's, so a step draws its stand-in in its own frame. Photos with a
thumbnail or a full preview in memory are left out. Only these three pictures
are kept, until the next step, and none at 100%, in Grid or after closing. The
thumbnail never waits for this read. Fit's scale is measured once a thumbnail or
the photo replaces this preview: that opens the file again and redraws the zoom
control. It crops the black bars to the photo's shape and applies the
codestream's orientation, as ImageIO does. It shows nothing when Exif's size or
orientation differs from the codestream's, when the bars hold a picture, or when
the colors aren't sRGB. It enters no other cache and is used in Fit and phone
size only.

A JPEG on a camera gets the same stand-in, also in Browser and Grid tiles: a
40-megapixel JPEG takes about 0.6 seconds over the cable, while its header came
when the folder opened. Its size comes from the JPEG's frame header and its
orientation from Exif. A tile keeps the small picture if the photo can't be read.

JPEG XL thumbnails decode the whole image on many threads. After Gallery
navigation to a photo with no cached preview, JPEG XL thumbnails requested
before that photo's full preview and the nearest neighbour's finish (at most one
second) go to a separate lane that starts one at a time; its backlog then drains at the thumbnail lane's
width. Leaving Gallery or retiring the session ends the yield immediately;
the matching deadline also ends it while Fit is still decoding. Otherwise, and always in Grid, they share the normal thumbnail lane. Dropped optional
disk writes are counted for measurement.

At 100%, document points equal source pixels/backing scale, giving one physical
pixel per source pixel on standard/Retina displays. `ActualSizeViewport` holds
normalized center position without publishing scroll traffic. The persistent
AppKit view clamps each aspect ratio and preserves an unscrollable axis for the
next larger image. S and folder close/change reset to center.

The Gallery slider spans 30–400%; Fit/pinch geometry spans 5–400%. Both use
native `NSScrollView` magnification. Below 100%, show the bounded full preview;
RAW uses `RawImageRendering` with tiles' Apple defaults. At 100%+, request
visible tiles plus their one-tile ring on the two-operation/128 MiB lane.
Visible tiles render before the ring, nearest the viewport's middle first; a pan
re-ranks tiles still queued.
Native pinch owns transforms until completion; occasional footer publications
avoid full-session redraw. S returns custom zoom to centered 100%, then Fit;
A toggles phone-size/Fit.

Retire a departing actual-size source before reporting tiles idle. Late
layout/scroll callbacks cannot restart it and strand the toolbar load count.
Explicit configuration may restart, including the same photo. Panning retires
unwanted coordinate request identities before pipeline cancellation resumes
waiters. Returning to a region renews its requests; old completions cannot remove
them or report a decode failure. Genuine failures still remain until retry or
until the tile leaves the wanted ring.

Fitted previews finish/cancel pinch with `NSMagnificationGestureRecognizer`;
native scroll views use live-magnification notifications and `NSEvent.phase`,
never obsolete `beginGesture`/`endGesture`. Completion is idempotent: fitted
preview hands off once, native magnification releases ownership for slider
changes. Drag panning converts window deltas through magnification, clamps edges,
and shares non-published viewport state with two-finger scrolling.
S reset interpolates scale/position over ten frames without store publications.
Reduce Motion skips it; scroll, drag, pinch, or slider interrupts it. Capture
visible position/scale on interruption before SwiftUI layout.

Fit/phone double-click maps the letterboxed image point to normalized source
position before entering 100%. Center that point, clamped at edges. Double-click
at 100% returns to Fit; background clicks do nothing, and S stays centered.

X overlay matches rendered Info histogram's 8-bit sRGB thresholds: 0–5 shadows,
250–255 highlights. Fit/phone use a 4,096-pixel warning preview. Exclude fully
transparent pixels from totals. At 100%, apply thresholds in the existing tile
lane with warning-mode keys, never a full source bitmap. Photo/mode changes
advance generations before old tiles display.

`review.rawDisplayMode` is shared by Settings/Gallery and applies immediately;
Grid/Browser retain fast thumbnails. Fitted RAW uses the two-operation full
queue, 4,096-pixel bound, and existing memory budget. Presentation mode separates
full/clipping keys; revision owns source identity. Camera-preview fallback
requires per-photo **Use Preview**. Labels reflect completed visible tiles:
show Preview while preview regions remain; a RAW-fitted stand-in counts as RAW.
Missing offscreen margin tiles do not delay labels. Apple RAW can differ from
camera JPEGs/editors; histogram analysis stays independent.

`review.appleRawDecoder` is shared by Settings/Gallery and defaults to Apple
Default. RAW 9 is opt-in on macOS 27 and requires each filter's supported
version. Prepare on-demand Core Image resources off-main with a 15-second timeout
and bounded 16-second wait. Failure stays unavailable; never substitute another
decoder or retry RAW 9 on CPU. Preview/clipping/lazy-source/tile caches distinguish
decoders; Fast and non-RAW keep shared keys. Source changes retire tiles/reject old
generations. Fitted/clipping publication compares decoder, mode, revision, and
cancellation.

Decoder benchmark: 2026-09-29, macOS 27/Xcode 27 SDK, three read-only uncompressed
X-T50 RAFs (XT508475, XT508539, XT508553), separate debug XCTest processes,
one pass per file/size. All supported 7/8/9, default 8. Timings include filter
creation/resource preparation.

| Render | Apple Default (8) | RAW 9 |
| --- | --- | --- |
| 1,024-pixel preview | 0.408–0.678 s | 0.777–0.821 s after first warm-up |
| First 1,024-pixel preview | 0.554 s | 6.213 s |
| 4,096-pixel preview | 0.255–0.655 s | 1.825–2.008 s |
| Central 1,024-pixel source tile | 0.032–0.122 s | 0.139–0.210 s |
| Test-process peak RSS | 459 MiB | 469 MiB |

RSS excludes Core ML/graphics helper memory. This single pass included concurrent
repository activity; it is not a device-wide guarantee.
The selected SDK's CIRAWFilter.h and [Apple's RAW 9 session](https://developer.apple.com/videos/play/wwdc2026/305/)
verify the API/resource contract.

Supported RAW primaries replace the rendered estimate with delayed Core Image
RAW histogram/clipping Quality cues. Disable presentation tone curves; render
extended-linear sRGB with luminance thresholds 0.002/0.995. This is demosaiced,
white-balanced sensor-derived RGB, not a camera-maker per-photosite histogram.
It cannot supply X overlay because that mask would not align with the rendered
preview.

`PhotoItem.contentRevision` keys include byte-exact absolute path, media kind,
size, scanned physical identity, and captured timestamps. Async thumbnail,
full-preview, metadata, histogram, 100% tile, and playback follow that revision:
rescans preserve item IDs even when bytes change. Keep filesystem lookups out of
`ImagePipeline.cacheKey`; lazy-cell recreation must not `stat` on the UI thread.
Reappearing cells seed from memory to avoid placeholders. FolderScanner captures
movie/audio duration, playability, codec, dimensions, and frame rate once on
bounded workers; filters/sorts/Info reuse them instead of reopening `AVAsset`.

Fresh sessions review RAW/JPEG separately and load both on bounded workers.
On 2026-08-07, 250 synthetic pairs took 0.061 seconds separate versus 0.051
seconds grouped. Grouped scans keep hidden JPEG enumeration facts lightweight.
The first split loads only missing metadata while Ready stays visible; subsequent
projections reuse enriched records without folder walks or metadata reads.

## Duplicate + burst grouped review

Analysis starts only on explicit request, never from opening/filtering/sorting/
navigation. `SessionStore` snapshots displayed IDs/revisions, runs one cancellable
utility task off-main, and accepts results only for the unchanged map. Rescan,
pairing, Close Folder, and file operations cancel/invalidate it. Results live
only in open-session memory; no disk cache, sidecar, network, or automatic
metadata/file action.

Exact matching buckets files by size, streams SHA-256 with one 1 MiB buffer,
and checks identity before/after reads. Changed files yield no suggestion.
Visual matching handles supported photo projections with ≤160-pixel ImageIO
thumbnails reduced immediately to 9 × 8 grayscale signatures. Skip buckets over
256 distinct signatures; cap near-hash comparisons at 50,000. Label all visual
groups **Likely Similar**. Capture requests return before identity/hash/preview access and use cached
still-photo dates only. Consecutive gaps are inclusive at 0.5–10 seconds; the
interval is not a maximum group duration or a shutter-press/camera boundary.
EXIF original/digitized/TIFF, subseconds and UTC offset
are retained; filesystem creation dates are explicitly inferred. Missing dates
are excluded. Equal timestamps use a stable ID tie-break.

Join equal hashes first, then one representative per existing component for
near matches. Never form Cartesian products: a 4,000-item/two-hash debug fixture
dropped from 5.95 seconds to about 0.024 seconds. Cache membership by mode and
sensitivity; filter/sort/rating project it. New analysis or structural change
clears membership. Capture headers show visible/total members, retaining one
survivor after filtering; normal sort determines group and member order.

Capture membership and interval changes reuse the single cancellable background
analysis owner, guarded by generation/revisions/interval. Late completion never
enters capture mode after navigation or Reset. The previous completed projection
remains during interval work; Cancel retains its interval. Optimized local
1k/10k/100k measurements on 12 October 2026: initial grouping 11.2/18.1/141.4 ms;
interval regrouping 2.4/15.9/141.8 ms. The first includes cold localization.
Exact/similar membership now uses the same detached owner, with cooperative
cancellation and mode/sensitivity/revision/generation guards. Pending work keeps
the previous completed projection; navigation cannot enter a requested mode or
replace another mode's completed cache. Capture input contains only cached
metadata; Analyze-all retains physical-file payloads.

Same-name XMP conflict preflight retains typed stable IDs, scan identities,
metadata snapshots, and exact paths. Apply resolution as one small main-actor
metadata transaction; parsing/family resolution/publication stay in bounded
workers. Applied batches invalidate the old plan and rerun selection/full preflight.

## Grid scrolling

`SessionView` owns one trailing `MetadataPanel` outside Gallery/Grid switching,
so toggles preserve debounced EXIF/histogram tasks. Keep secondary inspection
outside the media canvases.

Native wheel tests use current monotonic timestamps and await
bounds-change notifications for an isolated wheel before mixed phase/momentum events can cancel its animated displacement.
The standalone wheel fixture matches the collection document's opt-out from
AppKit responsive scrolling; XCTest has no live application event pump for its
concurrent event monitor.

Browser, Grid and read-only opening share `ReviewCollection`: one native
vertical document with arithmetic section/row geometry and reusable
cells: `MediaTileView` for items, hosted SwiftUI for group headers. Only viewport cells plus one row of overscan are
realized. A retired host stays in the window and takes an incoming tile in the
same pass; removing and adding it costs more than the content. Leftovers let
their photo go before entering a viewport-sized reuse pool, which releases
media tasks. A changed list or size sets the final scroll position
first, then realizes once. Hosts keep their content across projections of one
`owner` when the entry is equal. Tiles on screen are built at once and overscan
tiles one per frame; a row that scrolled out keeps its hosts until those need
them. Header/caption heights come from the same SwiftUI font templates as their
visible content. Immutable projections change only with their source
presentation; current and selection update observed cells directly. A view
switch, filter or sort builds one, so it reads `store.items` once and copies no
`PhotoFile`.
`gridColumnCount` remains unpublished navigation state.

Follow-navigation resolves the target directly, without realizing intervening
rows. Grid pointer actions suppress follow only for their final synchronous
current identity, so coalesced changes and filtered-out decisions cannot consume
a later keyboard follow. This uses no delayed clearing or extra scroll owner.
Manual scrolling stays idle. Physical-ID viewport receipts preserve the
browsed offset independently of the current photo through projection changes.
The document opts out of AppKit responsive scrolling: main-actor cell realization
does not promise the worker's extra overdraw region. Native wheel, momentum and
scroller handling remain active.

A tile's `ClickView` commits first mouse-up synchronously; only the second
click has `clickCount == 2`. Exclusive single/double SwiftUI `TapGesture` delays
selection. Forward exact modifiers, reject drags beyond eight points, and return
keyboard navigation ownership to the session.

Browser/Grid share `PersistentVerticalScroller`: native `.legacy`, autohide off,
with a real gutter. Subtract `PersistentVerticalScroller.gutterWidth` from Grid
column calculations. Keep native `NSScroller`; the former hand-drawn thumb stepped
under lazy-cell load. Resolve mounted scroll views synchronously; queue/coalesce
only the initial unresolved lookup. `configure` returns early once configured,
avoiding redundant `tile()` on every keystroke/drag.
Both Browser and Grid retain a viewport-height guard for short documents and
gutter-excluding, physically left-aligned content inside a flexible native document.
Only an empty tail may extend outside the clip. The bridge also
pins only the horizontal clip origin synchronously when it changes. Ordinary
vertical bounds notifications return immediately; no tiles/layout are rebuilt,
no per-scroll task is queued, and no scroll position is published to SwiftUI.
Keep this observer local to its mounted clip and detach/rebind on lifecycle changes.

## Filtering and derived data

Hierarchy sort computes directory component order once, then uses cached integer
ranks and chronological tie-breaks without I/O. Exact encoded parent bytes keep
Unicode-equivalent display paths separate. Filter-only changes reuse that order.
Camera, lens and subfolder sorts compare each distinct exact spelling once with
`localizedStandardCompare`, then place items by rank in one pass over the
chronological order (missing values last). Subfolder ranks dedupe bridged
NSStrings literally and are built at the first Subfolder sort, not during
preparation; all three are retired with the item structure.

Welcome drive discovery has one serial actor/coalesced refreshes. While visible,
refresh on topology/activation and every 30 seconds; stop polling on departure.
No per-volume tasks or recursive media scans.

Cache locale-folded `PhotoItem.searchableText`, capture day/year, aperture, shutter,
ISO, video resolution, frame rate, and codec at scan. Filters/sorts never reopen
files. Compare `captureDay` directly in `sameGroup`; avoid per-pair
`Calendar.current`. Date, camera, subfolder and file-type grouping read one
label per visible item (`captureDay`, `cameraLabel`, `subfolderLabel`,
`fileTypeLabel`), split where adjacent labels differ under `==` as `sameGroup`
does, slice `visibleIndices`, and take each group's ID and title from its first
member. Sort ranks can't mark boundaries: camera ranks compare localized, groups
with `==`. Other keys still copy items through `sameGroup`. Subfolder labels are
lazily bridged NSStrings (`deletingLastPathComponent`) with costly `==`, so the
facet pass's dictionary lookup also assigns each item a subfolder group ID
(equal IDs mean `==` labels). Sessions hand these to `rebuildItems`, which retires
them with the item structure; pure callers without IDs compare labels. Empty
facets skip deriving their labels.
`ProjectionEquivalenceTests` keeps the earlier projection as the reference.
One `PreparedPhotoFilter` prepares query, whole-day bounds,
and ranges before traversal. When folded text and every token are printable
ASCII, search compares bytes; other strings use the general `contains`
(`SearchMatchEquivalenceTests`). The performance checks bound date grouping
and two-token search as ratios of an ungrouped restore and an equal camera filter. Decision-only exclusions read each file's decision
alone (one lock, no snapshot); with a star or color exclusion, all three read one
mutable snapshot per file. Never immutable `searchableText`. Decision/star/color sorts use finite
buckets over a validated cached chronological permutation. Structural boundaries
validate chronological order once and sort exceptional arbitrary input. Metadata
edits reuse that permutation; missing/Mixed ordering and chronological ties stay
identical to the comparison sort. A decision that keeps every edited item's decision-filter
membership, under a non-decision sort with no search, quality-cue, recovery or
structural projection pending, keeps the projection and applies only the
selection and current-item rules. Camera-setting drafts
use 150 ms debounce and one valid filter assignment per commit. Search waits 50 ms
after a letter: with 17,000 photos a list change blocks the main thread for about
45 ms, so letters 90 ms apart still show on time. Above 20,000 photos it waits
150 ms, as a longer change would hold up the next letter. Measure the "typing
every" rows before changing either. Filter's own sections run on every letter:
read counts or make one pass without copying items (`captureBurstCoverageSummary`).

Date/exposure controls stay visible. Folder-wide full ranges are neutral and
keep unknowns visible; set internal flags only when narrowed. Rescan retains
narrowed bounds and expands untouched ranges. Parse only edited endpoints:
formatting cannot change stored precision, and real edits share one assignment.

Multi-selection Info uses cached metadata/byte counts for camera, lens, date,
size, and type summaries. Clean Up flushes filter debounce before confirmation
and target resolution so both use visible text. Scope uses cached folder/visible/
effective-selection indices without rescan.

Toolbar/Escape cancels scans. Advance `scanGeneration` before Welcome so late
progress, reads, or partial results cannot re-enter Ready.

`SessionStore` maintains:

- incremental Yes/No/undecided, Unrated/1–5/Mixed, and None/five-color/Mixed totals;
- cached type/camera/lens labels/counts, calendar-day counts, and exposure ranges;
- sort indices reused on filtering; Browser id/index entries per visible generation;
- visible day groups/day starts and one location map (global/group/local positions)
  for navigation, ranges, prefetch, and status; never scan `visibleIndices` or
  `visibleGroups` on every key;
- one `PhotoItem.id` → current-index map for stable selection/undo after rebuild;
  same-folder rescans snapshot IDs before clearing, then remap visible survivors;
- one physical-file ID → displayed-index map, including hidden JPEG IDs, so
  pairing cannot lose independent metadata/undo.

`FolderScanner.pairFiles` sorts exact paths/group keys, independent of enumeration
or Dictionary order. Pair only exactly one RAW/JPEG per stem across the entire
folder tree. Unique matches may cross subfolders; ambiguous/repeated names stay
separate. Fold ASCII case only on explicitly case-insensitive volumes; unknown
behavior uses exact bytes. Accents, composed/decomposed Unicode, and non-ASCII
case cannot collapse pairs.

Physical IDs are ASCII percent-encoded relative filesystem paths through
projection, selection, sidecars, and caches. Schema 3 requires
`percentEncodedFileSystemPath`, canonical ASCII encoding of valid paths, and
unique primary/hidden IDs in both readers/writers. Schema 1/2 migration uses raw
UTF-8 indexing to preserve distinct Unicode spellings; the marker prevents legacy
aliases colliding with literal-percent filenames.

Schema 4 adds volume UUID (conservative mount/device fallback), inode, size,
birth, and nanosecond mtime. Replacements cannot inherit ratings or auto-overwrite
saved sessions. Verified renames keep ratings; missing files keep dormant entries,
and returning exact files recover decisions. Persistence matching excludes
ctime for Louppe-owned rename/rollback; live plans refresh/enforce it. Capture
source directory before walking; recheck after metadata, session read, and before
apply. Preserve each ancestor's exact `lstat` identity to reject replacement
folders/dangling symlinks instead of treating them as ejected volumes. Devices
stay strict outside the source volume. Recaptured matching UUID sources may
change device on remount; absent/unreadable final folders retain strict checks.
Re-stat every physical file after metadata and again after persistence I/O.

Schema 1–3 sessions in their recorded folder migrate only with all saved names
present. A valid sidecar with another recorded path requires **Open Anyway**,
bound to its SHA-256 and recorded path; changes require fresh acknowledgement.
Rescan/read, match exact filenames, and write current-folder physical identities
only if all entries exist. Zero matches fails. **Open Folder and Forget Missing
Items** excludes only unmatched ratings; Close/Quit preserve both legacy copies.
Read obsolete path backups only when sidecar and identity-keyed backup are absent.
They have no Open Anyway, require confirmation as unowned legacy data, and
schema-4 entries still need physical identity matches.
Schema 5 adds independent stars/colors. Schema 6 stores exact original parent
bytes before first Source Organization so later priority changes rebuild without
nesting old layouts. Traversal has no depth cutoff; skip symlink directories and
package descendants to avoid loops while preserving deep archives.

Structural `items` changes call `rebuildDerivedData()` then `applyFilter()`. An opening's
worker prepares both for the unfiltered review, so Ready reuses its order and groups.
Rating changes use `transitionRatingCount` or deliberately replace batch tallies.

## Map view

Locations come from the header read that opening already does, so the map adds no
pass over the folder. Grouping runs off the main thread, once per zoom step for the
whole world. The main thread only picks pins: every group in the window, whatever the
window's size, and around it up to `MapCanvas.maximumPins` (600) in all, so a short pan
finds its pins ready.

A mark, a selection change or a step redraws only the pins it touches.
`SessionStore.publishMetadataMutation` tells `MapReviewState.noteMarked` which items changed,
`MapCanvas.updatePins` finds their pins through the zoom step's group index, and each pin keeps
running counts of Yes, No and selected. Menus and VoiceOver actions are built when they are
opened.

`LouppeSpeedMapTests` measures this with disposable in-memory items in an offscreen
1400 × 900 window. On 23 December 2026, release build, M-series Mac with other work running:

| | 20,000 photos in 200 places | 5,000 photos at one spot |
| --- | --- | --- |
| Collect the located items | 1.8 ms | 0.2 ms |
| Group 20 zoom steps, off the main thread | 27 ms | 1.3 ms |
| Zoom, main thread per frame | median 0.3, p95 6.6, max 14.1 ms | p95 1.8, max 2.3 ms |
| Pan, main thread per frame | median 0.2, p95 4.2, max 8.0 ms | p95 1.6, max 6.1 ms |
| Step to another item | p95 2.2 ms | p95 1.0 ms |

These times cover Louppe's work and AppKit layout. MapKit draws its tiles on the GPU in its
own time, which needs a visible window to judge.

Marking one photo with 20,000 on the map, the map's part on the main thread. The old build
redrew every pin, so its time grew with their number. Release builds, median of 40 marks,
load average 11.7 before, 7.8 and about 100 in the two runs after:

| Pins on the map | Before | After |
| --- | --- | --- |
| 1 | 1.43 ms | 0.04 to 0.11 ms |
| 59 | 4.04 ms | 0.04 to 0.05 ms |
| 125 | 5.87 ms | 0.04 ms |

Marking all 20,000 at once changes every pin. It takes the map 3 to 10 ms, as before.

Reading locations adds nothing measurable to opening 5,000 disposable files. Release builds
of 1.16 and of the map view on 24 December 2026, two runs of three each in the order before,
after, after, before, load average 8 to 10:

| | Before | After |
| --- | --- | --- |
| First opening, no cache (median of each run) | 737 and 533 ms | 526 and 532 ms |
| Opening again, RAW and JPEG separate | 126 and 118 ms | 116 and 122 ms |
| Opening again, RAW and JPEG together | 130 and 116 ms | 115 and 123 ms |

The 737 ms is the first run of the series and includes warming up.

```sh
LOUPPE_SPEED_FILTER=LouppeSpeedMapTests ./Tests/run_speed_tests.sh
```

## Clean Up lifecycle

Pair-component scope tests its own displayed index. Separate never borrows
partner inclusion; Together shares the pair index. Confirmation counts and
operations use fresh worker snapshots. Menu availability uses main-actor counters
for All (the archive folder scope), Filtered, and Selected.
One byte per displayed item records conservative decision and physical-pair-member
eligibility. Structural rebuilds refresh it after pairing and the physical-file map;
item replacement/reset clears it. Decision publications update only affected
displayed indices, including keyboard/menu edits, clear, Undo, and recovery. A
batch decision passes its target indices and the one state it wrote, and Undo
passes each item's decision as read back after restoring it, so these counters,
archive review counts and folder progress need no second ID mapping or re-read. Mixed
pairs have no rating-based eligibility; content revisions are not decision keys.

Archive-scope changes rebuild All counters and membership. Visibility publication
rebuilds Filtered and Selected; explicit selection changes rebuild Selected, and
current-item changes rebuild it only for the empty-selection fallback. Changing
the Clean Up scope selects existing counters. Each menu enablement read is O(1),
with no candidate set construction or metadata walk. These counters never select
files for confirmation, Trash, or Undo; those paths resolve and validate afresh.

1. Main actor resolves indices and snapshots values.
2. `CleanUpWorker` runs Trash/restore, throttling progress to about 100 ms/50 files.
3. Main actor applies once, rebuilds derived data, and snapshots a save.

Each move/restore gets a generation token; delayed progress cannot overwrite
subsequent Undo. During `isCleaningUp`, block ratings, navigation, selection,
undo, rescan, switching, export, and Quit. Scrolling, Info, panel visibility,
and mode switching remain available. Use a non-interactive overlay. Refuse Quit until the
worker finishes so partial RAW+JPEG rollback can finish.

`mergeRestoredItems` restores in O(n+k), preserves survivor order, and omits only
photos whose Trash files could not be restored.

## Process-crash file-operation journal

`FileOperationJournal` records Copy, Move, Source Rename/Organization/undo, and
Trash/undo as immutable plans in `~/Library/Application Support/Louppe/Operations/` before mutation. Activate
by atomic rename. Each file advances its own `steps/` checkpoint: file 9,000
rewrites one small record, giving O(1) per step and O(n) per batch.

One exclusive Operations-root advisory lock spans worker/recovery lifetime.
Other processes cannot inspect/start transactions until release or OS process
exit. The bundle's single-instance declaration is secondary to this lock.
Under it, refuse new work until older active journals are reconciled.

Plan v3 records exact source/destination/temporary/resolved Trash bytes.
Reconstruct without Swift normalization; malformed, relative, noncanonical, or
mismatched paths retain retryable journals. v1/v2 stay readable. XMP Copy/Move's
version-4 extension identifies media, unchanged application packets, generated
packets, and fully selected families' retired sources, sealing source/prepared
SHA-256 digests. Preserve v1/v2/v3 recovery semantics.

Trash recovery commits forward without searching/restoring protected Trash;
only explicit session Undo restores. Export resolves symlinks through raw POSIX
and carries that selected directory unchanged into workers. Target construction
cannot use Foundation standardization. Decode plans only when:

- every path is absolute/canonical and globally disjoint by bytes/resolved aliases;
- destinations/temporaries do not alias sources or other owned inodes;
- manipulated paths cannot enter journal storage;
- destination/temporary roles match operation kind; reserved names identify
  the recorded operation/step.

Copy may read distinct hard links. Move/Clean Up/Trash undo reject them before
mutation; even one source with link count >1 is unsafe because rename alters
shared metadata and pre-checkpoint Trash cannot identify a unique entry.
Operation-owned inode aliases are always refused. Commit records repeat operation
ID and SHA-256 of raw immutable `plan.json`. Preserve exact legacy v1 markers,
including authentic empty committed plans. Inspection/listing errors mean
unresolved recovery, never an empty root.

Plans/checkpoints capture volume/device/inode, size, birth, mtime, and ctime.
Verify identity before moving/removing; never overwrite. Disconnected, replaced,
or rewritten sources leave retryable journals. Volume UUID supersedes changing
mount/device numbers. Source checks include ctime; created-copy checks exclude it
because asynchronous provenance may change ctime without changing bytes or
volume/inode/birth/size/mtime. Clean Up also ignores ctime when it compares files
bound for the Trash with the scan (iCloud, tags, permissions), then plans and
enforces their current identity; a pair member that stays must match exactly.

Export stages through `.louppe-<operation>-<index>.partial`: before rename the
journal owns the temporary; afterward its staged identity owns the destination.
Trash writes `.started` before `trashItem`; if no returned URL was recorded,
recovery preserves the Trash decision without inspecting protected directories.
A paired Trash interruption remains nonblocking attention until Retry or **Keep
Files As They Are**, which retires metadata only.

Generated XMP uses the planned temporary and sealed digest instead of Copy's
source-byte comparison. Publish a complete started packet only with an exact
digest; remove incomplete packets only after inode checkpoint. Move recovery
removes generated packets for rollback and keeps completed families; restore
incomplete source retirement, finish fully checkpointed retirement forward.
Retire canonical sources only after all family media/generated/application
records complete.

Move accepts the same known volume, checks source before mutation, and uses
`renamex_np(..., RENAME_EXCL)` for both transitions. It preserves inode or fails,
including `EEXIST`/`EXDEV`, never implicit copy/delete. Use Copy across drives.
Cross-volume Move requires an explicit copy/flush/verify/checkpoint/delete
transaction and recovery tests before enabling.

`DurableFileIO` orders power-loss protection: sync plan before activation;
sync created copies and affected rename/removal directories before checkpoints;
fully sync commit before retirement. Cross-directory rename flushes destination
before source, preferring two recoverable names to none. macOS owns
`FileManager.trashItem`; `.Trash`/`.Trashes` open/fsync is not required.
Retire by exclusive `.retired` rename and full root sync before bounded recursive
cleanup. Checkpoints recapture exact worker-proven identity. Duplicate cleanup
moves a candidate between the two owned paths, repeats byte comparison with
fresh ctime checks, then unlinks nonrecursively. Sidecars/backups follow write
-> sync -> atomic replace -> directory-sync. Post-side-effect flush failure
retains journals and requires recovery rather than success.

`SessionStore` recovers off-main. Active reconciliation blocks conflicting work;
unresolved attention blocks only new Copy/Move/Source Rename/Organization,
Clean Up/Trash, and Trash undo. Review, ratings, navigation, open/close/rescan,
saves, updates, and Quit continue; requested launch folders still open. Suggest
reconnect only for reported unavailable volumes. Rescan only the exact current
source folder affected by recovered moves. Keep staged/completed copies and
publish verified temporaries durably without the source mounted. Completed Move
items stay at destination; incomplete items/pairs restore source.
**Keep Files As They Are** accepts only canonical UUID journals, atomically
renames to `.forgotten`, and preserves contents/media; refuse arbitrary
`.operation` files. Only `LouppeApp` enables launch recovery. Test stores default
to none and inject disposable journals, never live photographer operations.

Persistence has its separate stable-identity lock pair for the whole
sidecar/backup CAS. Acquisition is nonblocking with a short deadline; contention
is retryable and cannot freeze Close, switching, or Quit.

## Export lifecycle

Main actor evaluates one pure decision + stars + color AND predicate and snapshots
items/exact file counts. `ExportWorker` runs Copy/Move off-main with
`ThrottledProgress`; apply one result. `ExportWorker.makePlan` reserves names
with one suffix per photo/XMP family, preserving RAW+JPEG/canonical XMP/application
basenames. Reject normalization-equivalent internal names before searching.
Cancellable search checks reservations before I/O and caches next suffixes by
complete normalized family, avoiding quadratic repeated-name planning.

`XMPExportPlanner` resolves complete live stem families and prepares merged bytes
before journal activation. Cancelled source inspections stop between directories
and in bounded member/entry batches while resolving families; an in-flight
Foundation directory read must return before cancellation can be observed.
Version-4 plans bind every media/XMP source,
temporary, destination, identity, role, and digest before mutation. Failed/cancelled
pairs roll back; earlier completed photos remain. Staged/flushed copies survive
source disconnect. Move retains rollback. Transfer fully selected canonical XMP
only after durable merged destination; packets shared with unselected members
stay at source and are copied.

`MultiDestinationExportPlanner` is Copy-only. Pure membership assigns each item
to one explicit typed route, unmatched, or blocking overlap. Validate/freeze
folders, reject duplicate resolved destinations/empty routes, and sum capacity
by volume. Combine per-route `ExportWorker.Plan`s before one journal activation.
No fallback includes unmatched files. XMP stem families must stay in one route;
refuse splits that would generate competing sidecars.

`SessionStore.activeFileOperation` alone owns Clean Up, Copy, Move, Rename, and
Organization. Block switching, rescan, rating/selection, undo, Clear All Ratings,
conflicting work, updater installation, and Quit. Keep one `ProcessInfo`
`idleSystemSleepDisabled` activity through the transaction/recovery. Display
sleep remains enabled; lid-close sleep cannot be overridden.
After wake, transient source-device/I/O errors allow up to 60 awake seconds for
exact journal-bound identity, then one retry only if no temporary exists.
If `copyItem` leaves a partial, checkpoint identity before rollback; remove only that inode through the
two reserved paths. A complete pre-staged Copy requires source revalidation and
byte equality before publication. Unrecorded legacy partials remain untouched.
`finishExport` clears state; Move removes completed IDs, clears stale undo,
rebuilds/filter/saves. The modal sheet blocks rating/navigation keys.

Ordinary preflight freezes inputs and runs off-main (`validatingDestination`)
with its own lease and a Cancel button. Only the newest current result proceeds;
cancel, dismissal or a newer request discards late results and releases access.
Nothing is journaled or written and `activeFileOperation` is not claimed until
it finishes. Move's per-source volume loop is cancellable. Routing preview rows
are lazy per file and per unmatched item.

`ExportDestinationValidator` resolves symlinks, refuses source/descendants,
checks write permission and Copy capacity. Same-volume Move needs no full-size
free space. Preflight and workers probe exclusive-rename capability on bound
parents: known unsupported Copy/Export Move destinations fail before media or
journals exist; unknown capability keeps syscall validation. ExFAT-source → APFS
Copy remains supported; Source Organization/Renaming retain their scoped fallback. Workers receive that resolved path plus device/inode/birth binding,
so retargeting chooser aliases cannot redirect writes. Copy opens matching
parents before journal activation for ordinary/XMP/multi-route plans, creates
media/generated temporaries with `openat`, preserves metadata through Apple's
`fcopyfile`, and publishes with `renameatx_np` in the same held directory.
Pre-start replacement returns a retryable error without journal; later change
retains evidence and **Keep Files As They Are**. Move also checks parent identity
before starting and retains journaled renames. Cross-check ambiguous zero from
important-usage capacity with `statfs` to avoid false full-volume reports from
File Provider.

## Source Organization lifecycle

`SourceOrganizationPlanner` takes immutable All/Filtered/Selected snapshots and
all session sidecar-family members. Build hierarchy from checked level order;
reserve exact destinations. Existing targets, converging sources, split shared
XMP, or unsafe components block the entire plan; no collision suffixes.
Preview runs off-main and polls cancellation throughout, so scope/order changes
retire stale work.

`AppDateFormat` uses the Mac's effective short date for **Full date**, including
custom formats. **Year and month** and **Year** inherit its field order, widths,
and separator. Existing
folder uses schema-6 original parent bytes at top-level/full depth. Unchecking
flattens into chosen levels; retain old folders even when empty.

`SourceOrganizationWorker` activates `.organizeSource` before directory creation
or moves. Revalidate opened-folder identity, create only normal descendants via
exact POSIX paths, then execute confirmed `ExportWorker.Plan` with exclusive
renames. RAW+JPEG/eligible XMP shares one rollback group. Leave `.acr`, unsupported,
hidden, and unrelated files untouched. Success rescans that folder and pushes
`.restoreOrganization` to session undo; ⌘Z journals the reverse move and rescans.
Neither direction removes directories. Recovery keeps completed groups at
destination and restores incomplete groups, as Export Move does.

Record source filesystem type. ExFAT lacks `RENAME_EXCL` and may return `EINVAL`,
`ENOTSUP`, or `ENOTTY` for directory sync. Warn before enabling reduced durability.
After journaling but before media moves, two random owned probes verify
Foundation refuses an occupied target, then preserves inode/bytes on a free-target
move. Remove probes afterward. Only ExFAT Organization/Renaming, rollback, undo,
and recovery use this Foundation path. Recheck devices before every move and
identity afterward; tolerate only unsupported directory-sync errors. APFS
requires exclusive rename and directory sync.

## Source Renaming lifecycle

Source Renaming has its own Info/batch UI and reuses Organization's
snapshot → plan → background move → rescan boundary. Date parts use the Mac's
preferred short/custom date format through `AppDateFormat.day`, with unsafe
filename characters sanitized; time uses fixed `HH-mm-ss`. Camera, lens, and
original-name parts are sanitized too. Sequence follows capture time/stable ID,
independent of visible sort. Preferred date formats do not guarantee chronological
filename sorting.

Keep source directory/extension and reserve filenames plus directory+stem
families so unrelated RAW/JPEG cannot become paired on rescan. Existing targets,
duplicate output, case aliases, ambiguous/shared partial XMP, or Lightroom
`.acr` companions block the whole plan. Canonical/extension-qualified XMP follows
complete families without packet rewrites.

Journal `.renameSource` before mutation and `.restoreRename` for ⌘Z.
RAW+JPEG/XMP is one journal item even when reviewed separately: retain complete
families or roll back incomplete ones as a unit. Rename/undo rescan instead of
mutating immutable `PhotoFile` paths. Physical identity preserves ratings while
ordinary scan remaps current, selection, stars/colors, and original parent metadata.

## Prepared session index

`PreparedSessionIndex` owns pure item-ID, sort, filter, group, header, and
visible-position maps. `SessionStore` publishes arrays; logic tests need no
window/observable object. Instruments signposts are **Rebuild Item Index**,
**Sort Session**, **Filter Session**, and **Build Visible Groups**; inspect them
before algorithm changes or another map.

Synthetic 1k/10k/100k fixtures on 2026-07-26, conservative unoptimized build:

| Items | ID map + camera sort | JPEG filter + 25 groups/locations |
|---:|---:|---:|
| 1,000 | 13 ms | 1 ms |
| 10,000 | 117 ms | 8 ms |
| 100,000 | 1,607 ms | 104 ms |

Comparison baselines, not fixed pass/fail limits; CI varies. Assert structural
counts/all locations. Grid groups use metadata-derived stable IDs so removing
first members does not recreate surviving sections.

`FolderScanner.sortItems` uses `PhotoSort()`. Prepared indexing validates/caches
its chronological permutation at structural boundaries; already ordered scans
need only a linear check. Default and finite metadata sorts reuse it. The pure
`rebuildSort` entry point accepts arbitrary input; `rebuildPreparedSort` requires
unchanged immutable items, with `items.didSet` invalidating the permutation.
Sort-only changes retain item-ID, physical-file and portable-recovery maps;
structural changes rebuild them before filtering. Finite metadata sorts retain
item-indexed bucket ranks; grouping and unchanged-group checks reuse them until
the next sort rebuild (every review-metadata change re-sorts).

Quality-cue filtering borrows a dense, item-order numeric match array from
`SessionStore`; one byte per item replaces the extra warning-array and filename-set
pass. The four rules share classification with displayed warnings. Masks are
prepared lazily with one preference snapshot, invalidated on both preference
paths and structural/source changes, and updated only at revision-accepted
measurement slots. The pure index treats empty selected cues as unrestricted,
even when a caller provides masks. Sorting/ratings retain classification;
ordinary facets, groups, selection and current-item policy remain authoritative.
The array is never retained by the prepared index, avoiding copy-on-write
whole-array edits during background completion. Group/presentation projection
still scales with visible results; this is not constant-time filtering.

## Selection state

`SelectionState` owns explicit indices/stable IDs, range, edge, command-toggle,
rubber-band, filter intersection, and rescan remapping. `SessionStore` publishes
projection and owns current/playback/prefetch side effects.

Empty explicit selection means current visible item; zero filter matches means
empty effective selection. Logic/app XCTest cases prevent rating hidden media
or remapping stale numeric positions. After filter/restore, surviving explicit
selection determines current in prepared visible order, keeping Gallery,
keyboard ratings, and highlighted selection aligned.

Read-only Opening applies the same implicit-current, range and Command-toggle
rules directly to its immutable inventory and existing ID map. Ranges visit only
their span; choosing a surviving current visits only selected IDs. Selection never
builds a prepared index, scans metadata, or changes inventory/metadata overlays.

## Verification

Follow [AGENTS.md](../AGENTS.md) for build, test, and real launch. Performance
changes also run `./Tests/run_performance_checks.sh` on disposable media with
macOS Trash access for round trips. Never test Clean Up on irreplaceable originals.

## Cue refresh lifecycle, 12 October 2026 review

Each quality-check generation retains its own folder-access lease through worker
exit. Folder transitions, file operations, recovery and Quit retire that generation;
late evidence cannot publish across the boundary. Canceling Quit resumes checks.
Tile evidence publishes in pairs; active filter projection skips unchanged any-cue
matches, coalesces changed matches to 100 ms during rapid interest changes, and
flushes before adaptive rest, ordinary Pause and final completion.
Large-folder projection/memory measurements remain AUD-06 work; numeric cue
classification is now cached and updated per accepted measurement.

Quality coverage retains exact photo/measured counts. Item replacement invalidates
both evidence and counts, including pairing/rescan/empty sessions. Source-changing
operations and recovery also invalidate before rollback can refresh shared file
identity without replacing items; active cue filters drop invalid matches.
Accepted revision-bound evidence adjusts measured count once; ordinary pause,
Quit cancellation and Copy keep completed evidence. The getter performs no folder
scan. Cue matches reuse the accepted generation without rebuilding filename sets
or file revisions; visibility/group/presentation projection still traverses the
session. See the 14 October cue-filter review for measurements.

Persistence emits compact JSON with sorted keys and ISO8601 dates through the
same encoder used by durable saves. Exact-byte CAS, schema/history validation,
512 MiB ceilings, generation ordering and sidecar/backup durability remain in force.

## Historical evidence

Dated measurements, failed attempts, and validation records are under
[Docs/Archive](Archive/). See the [development guide](DEVELOPMENT.md#historical-records) for
the layout and the [backlog](../../BACKLOG.md) for open work.
Machine-specific usernames in archived paths are redacted for publication;
unredacted originals stay outside Git in the owner’s local media library.
