# Folders

Opening a folder: finding its files, pairing them, reading details, showing something
early, pins, drives and the folder tree. Read this before changing
`Sources/Louppe/Folders/`. Saved marks are in [Session.md](Session.md).

| Subject | Type |
| --- | --- |
| Finding files, pairing, IDs | `FolderScanner`, `FolderScanner.DiscoveryWalk` |
| The whole opening, off the main actor | `SessionOpeningWorker` |
| What shows before Ready | `OpeningSessionState`, `OpeningArchiveScope` |
| Requests from Finder, the Dock, drops | `FolderOpening`, `FileSelection` |
| Details kept between openings | `ArchiveMetadataIndex` |
| Folder tree, its positions | `ArchiveFolderIndex`, `ArchiveNavigationMemory` |
| Pins and preparing them | `PinnedFoldersStore`, `PinnedFolderPreparation` |
| Drives on Welcome | `ConnectedDrives`, `ConnectionSpeed` |
| Files with unreadable names | `LeftOutItems`, `LeftOutBanner` |

## Finding files

- The walk lists names with `readdir` and asks the disk only about folders and media,
  because reading every entry's attributes dominated opening on exFAT. Results must
  equal FileManager's byte for byte: URLs, IDs, facts, identities and order. Saved marks
  and caches key on them. `FolderScannerDiscoveryTests` checks this, also on other
  file systems.
- Keep the checks for hidden files and packages. exFAT and FAT keep them in `._name`,
  so an entry with one asks the system. Other unknown file systems ask for every entry.
- Never follow a symbolic link or enter a package. Skip Capture One's and Lightroom's
  own cache folders. There is no depth limit.
- The order of results must not depend on which worker finished first.
- Cancellation goes through `CancelFlag`. `Task.isCancelled` is always false on the
  GCD threads that do the work.
- A subfolder that can't be read, or an entry that can't be identified, fails the scan
  where people see it. An incomplete list must never become a saved session.
- The only exception is a name that isn't valid Unicode, which macOS can't open. Louppe
  leaves it out and names it for as long as the folder is open. Only the bytes of the
  name decide: a folder with a valid name that can't be read still fails the scan, and
  so does an opened folder with nothing else to show. Such an entry of unknown type that
  can't be inspected counts as a folder, because it may hold originals.

While a folder is left out:

- Its files can't be reached by any command, and their saved marks stay in the session
  file.
- A session of format 1 to 3 with missing names can't be upgraded or replaced, because
  the files may be inside.
- The folder above it stays in the tree, and a `CaptureOne` folder holding it isn't
  skipped as a cache.
- A JPEG inside it can't make a RAW's match ambiguous, so a pair may form that separates
  once the folder is renamed.
- Show such names on one line, without control or direction characters.

## Pairing

- A RAW pairs with one file of the same stem: JPEG, else HEIF, else JPEG XL. JPEGs may
  lie in another subfolder. HEIF and JPEG XL must lie beside the RAW, because phones
  reuse names like `IMG_1234`. Two candidates pair nothing.
- Ignore the case of ASCII letters only on a volume known to do so. Accents and other
  spellings never merge.
- “Trash Paired JPEGs” and “Trash Paired RAWs” act only on JPEG companions.
- The hidden JPEG's details are read at the first switch to Separate, off the main
  actor, and its identity is checked before and after.

## Opening

- `SessionOpeningWorker` prepares files, details, marks, facets and the first sort. The
  store takes one complete result whose generation is current. Until then `items` is
  empty and nothing can be marked, sorted, filtered, saved or changed on disk.
- Identity is captured at discovery, before a fresh preview shows, and around each read
  of details. One last check of files, folders and the opened folder comes after all
  slow work, right before the result is published. A hit in the index needs no read. Use
  a fresh volume lookup per pass, or a reused device number could pass for the old
  drive.
- The early decode of the sidecar is reused only if the later read finds the same
  SHA-256. Every exit cancels it and waits for it, so it never outlives the access to
  the folder.
- A newer request retires the older one at once, also during bookmark lookups and
  recovery. Cancelled work keeps its folder access until it has stopped, and its result
  never shows.
- Progress publishes at most every 100 ms, as one value.
- After a failure, Welcome says why and never suggests Rescan, because no folder is
  open.

Before Ready:

- `OpeningSessionState` is a read-only view for looking, moving and selecting. Cached
  details of a pin may show even before discovery. They may be out of date, show no
  marks, and never feed the scan or a save.
- It opens on the folder and photo Ready will restore, if the folder's identity and the
  file's revision still match. What the person does there wins over remembered
  positions.
- Ready takes over the selection and position only for files that are exactly the same,
  and a position only if Ready shows it. It finds the shown folder again by identity, so
  a renamed one stays selected.
- A rescan of an open folder shows no preview and keeps the filter and selection.
- Small folders with every detail in the index skip the preview. A second view costs
  more than it shows.
- `SessionView` stays mounted from the first preview through Ready. Only navigation,
  view, Browser, Info and Esc work until then.

## Details kept between openings

- `ArchiveMetadataIndex` is disposable. A hit needs the same path, size, dates, inode,
  reader version and time zone. Renamed or replaced files are read again. A failed read
  isn't remembered as an answer.
- On a volume with a UUID, the UUID stands for the device number and mount path, so
  another port or a name like `Card 1` still hits. Without one, both must match.
- It holds no marks and no fingerprints. It can be missing or damaged without harm, and
  its failure can't fail an opening.
- After an update of macOS the entries are used and read again after Ready. That job
  must not change originals, sidecars or marks.
- It is written after Ready and never delays it or Close. Quit cancels it. A writer
  whose file changed since it was read drops its result.

## Selected files

- Opening some files of a folder uses the folder's sidecar, but only the chosen names
  become items. No subfolder is entered, so no command can reach the rest. Marks of the
  others stay in the session.
- Refuse it if the session needs proof, migration or a move, or if a chosen file took
  another saved file's name. Only the whole folder can settle that. An old mark attaches
  by identity only, never by name.
- It stays out of recents, folder memory, pins and the index, which describe whole
  folders.
- If macOS shared only the files, use a grant that exists or ask for the folder.
- Media register as Viewer and Alternate, so the default app stays. Text files don't
  register.

## Requests from outside

- Finder, the Dock and drops go through `SessionStore.openFolder`, for recovery, safe
  switching and access. The app delegate keeps early requests until the window is there.
- Check the gates for running jobs and dialogs again right before opening. Read folders
  off the main actor.

## The folder tree

- Choosing a folder filters prepared lists. It never scans, and one session and one
  sidecar stay in charge. Folder queries read only that folder's entries.
- Together, an item belongs to a folder if either file of the pair lies in it, and
  totals count it once. Separate never borrows the partner's folder.
- A mark updates counts and never reloads the outline. The tree rebuilds only when files
  change.
- Collapse All changes only what is shown, never the folder in use. Expanding and
  collapsing use one native call; one call per folder took 13 s for 10,000 folders.
- The outline doesn't take keyboard focus on a click, so the arrow keys keep moving
  through photos. Tab, Full Keyboard Access and VoiceOver still reach it.
- Folder memory (`ArchiveNavigation.json`) is bounded, like pin positions, belongs to a
  folder's identity and is separate from marks. Its failure shows a warning, never
  blocks Close and allows no change to files. Damaged memory is set aside, not
  overwritten.

## Pins and recents

- A pin is a bookmark plus the folder's identity, in its own file in Application
  Support. Check identity before opening. A missing pin stays with Locate and Unpin.
  Never fall back to its path.
- Change pins only from the document read under its lock, never from a cached copy.
- Resolve bookmarks outside the pin actor and its lock, each on its own, so that a
  server that doesn't answer delays nobody else. Apply a result only if the pin is still
  the one that was checked, and never over a pin or open verified since the check began.
- Recent folders load the same way. One that can't be reached is hidden and kept.
- `PinnedFolderPreparation` reads details of pins while Welcome is idle. It reads no
  marks, writes only the index after the same identity checks as an opening, starts no
  thumbnails, and stops for any opening, Quit, or an unmount. Its off switch is
  `defaults write com.alexandermarkin.louppe disablePinnedFolderPreparation -bool YES`.
  Tests never prepare unless one injects a configuration.

## Drives

- `ConnectedDrives` reads names, sizes and Disk Arbitration UUIDs. Before the person
  picks a folder, never read the drive's files or identity, or macOS asks for access.
  Leave out a drive without a UUID.
- Check the identity again after reading the size and before the folder chooser opens.
- Discovery runs on Welcome only and stops during review. No scan of a whole drive.

## Background work

- `ForegroundWorkCoordinator` lets navigation go first. Wait for it between units of
  work. Each wait ends after 750 ms, so the work still advances. Required saves, folder
  changes and Quit never wait for it.

## Check

- `Scripts/test.sh --filter 'FolderScanner|SessionRatingRecovery|Opening|Archive|Pinned|FileSelection|Undecodable|ConnectedDrives|OSBuild|StagedBrowse'`
- Other file systems: set `LOUPPE_DISCOVERY_FIXTURE_PARENT` to a folder on a disposable
  exFAT or HFS+ image.
- Speed: `LOUPPE_SPEED_FILTER=LouppeSpeedOpening Tests/run_speed_tests.sh`, and the
  `open` path of the [feel tests](SPEED_TESTS.md#feel-tests).
