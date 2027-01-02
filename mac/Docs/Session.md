# Session

The open folder's items, decisions, selection, undo, and how decisions are saved and
found again. Read this before changing `Sources/Louppe/Session/`. How a folder is
opened is in [Folders.md](Folders.md).

| Subject | Type |
| --- | --- |
| Session state, commands | `SessionStore` and its `SessionStore+…` extensions |
| Files, items, ratings, saved format | `PhotoFile`, `PhotoItem`, `Rating`, the `…Sidecar` and entry types |
| Sort, filter, groups, positions | `PreparedSessionIndex`, `PreparedPhotoFilter` |
| Selection | `SelectionState` |
| Sidecar, backup, locks | `SessionPersistence` |
| Marks of files that changed or moved | `SessionRatingRecovery`, `SessionRecoveryPolicy` |
| Sessions of other folders | `NestedSessionMerge` |

## Items and decisions

- Decisions belong to physical files (`PhotoFile`). Pairing is a projection: switching
  RAW and JPEG between Separate and Together changes no file's data and needs no rescan.
- Two files of a pair with different decisions make a Mixed item. It counts as Unmarked
  and is safe from Clean Up by rating. Rating a pair updates both files.
- Copies of a `PhotoFile` share one locked store for decision, stars, color and dates.
  Keep mutable fields out of the item array: copying it for one mark took 20 ms at
  100,000 items.
- A mark on a published photo must call `publishMetadataMutation` in the same
  main-actor turn, because marks live outside `items`. `reviewStateRevision` is no
  substitute, since a filter change advances it too.
- After changing `items`, call `rebuildDerivedData()` and then `applyFilter()`. Reset
  `visibleIndices` in the same turn, and keep the bounds check in `visibleItem(at:)`.
  Stale indices once crashed Rescan.
- Update rating counts by the change, not by a recount.
- Yes and No toggle through `Rating.resolvingDecisionToggle`: they clear only if every
  target already has that decision. Clear Decision always clears. A cleared mark gets a
  date, so an older one can't come back.
- Only a new mark moves on: to the next item still visible after the last target, in the
  order before the mark, without wrapping. At the end it stays, or takes the closest
  remaining one before it if the filter hid it. The current photo counts only if it was
  marked itself. With “advance” off, stay, but never on a photo the filter has hidden.
  Ignore key repeat for Yes and No.

## Selection

- An empty selection means the current visible photo (`effectiveSelection`). If the
  filter shows nothing, it means nothing, so a command never reaches a hidden photo.
- `SelectionState.itemIDs` is the truth, and `selectedIndices` its projection onto the
  current items. A structural change clears both or carries the IDs over. Remembered
  positions in the array mean nothing after a rebuild.
- After a filter or restore, a surviving selection decides the current photo. If it
  doesn't hold the old one, take its first member in visible order.
- If a late result hides the current photo, Gallery asks for a choice and rating
  commands have no target.
- Commands on a selection flush a pending search first, so a photo about to be hidden
  gets no mark.

## Undo

- Decision, star and color steps share a memory budget (`UndoHistory.byteBudget`).
  The oldest go first and the newest always stays. Clean Up, Organize and Rename steps
  are never dropped for memory, because they are the way back to moved files. They count
  only towards the limit of 500 steps.
- Clear All is one undo step, one publication and one save.

## Sort, filter and groups

- Filters, sorts and groups never open a file. They read values cached at the scan.
- `PreparedSessionIndex` stays pure, without window or observable object. Look up
  positions in its maps. Never walk `visibleIndices` or the groups on a key press.
- Group boundaries compare labels with `==`. Sort ranks compare by locale, so they
  can't mark a boundary.
- A file's folder is compared by exact encoded bytes, so names that look the same stay
  apart.
- Editing one bound of a range keeps the other's stored precision. Parse only what was
  edited.
- A full range hides nothing, and files without the value stay visible.
- Quality-cue filtering borrows one byte per item and must not keep the array, or a
  background result would copy all of it.
- Typing waits 50 ms, or 150 ms above 20,000 photos. Read the “typing every” rows of the
  [feel tests](SPEED_TESTS.md#feel-tests) before changing that.
- In a subfolder, file commands, Clear All Decisions and Clear Stars and Labels reach
  only that folder and say so in their label.
- App preferences for review (`ReviewPreferences`) never go into a sidecar. Layout
  defaults apply only to a new folder. Rescan keeps the view, sort and dividers.

## Saving

- `SessionPersistence` is the one actor that encodes, checks and writes. Write, flush,
  replace, flush the folder. Encoding is compact JSON with sorted keys.
- Every save carries the opened folder's identity and the SHA-256 of the sidecar it last
  saw, and checks both right before replacing it. Path and scan date never prove which
  session is current.
- Reading, revision checks and writing share a 512 MiB limit. A larger snapshot fails
  before anything is locked or changed.
- If the sidecar can't be written, the backup in Application Support may take the save.
  Touch the backup only after the sidecar's full flush. If both fail, the folder stays
  open and **Retry Saving** shows. Never use a silent `try?`.
- A rename followed by a failed flush proves only what was seen. The save counts as safe
  after a folder flush under the lock, or with a fully synced backup. Until then the
  session stays dirty.
- Generations order saves, and sequence numbers refuse late ones. A retry keeps its
  number.
- Folder changes and Quit wait for a safe save without blocking the main thread. Never
  use a semaphore there. They refuse while changes are unsaved. A session without
  changes starts no write, and a failed optional repair never blocks Quit. A save in the
  backup only is enough to quit.
- A mark is saved after 500 ms of rest and at the latest after 5 s. The save state
  publishes on `SaveActivity`, not on the store, which would redraw the window.

## Which folder is it

- Capture `SourceFolderIdentity` before the scan and check it after the scan and after
  reading. Volume, inode and birth date identify the folder. The birth date alone may be
  off by 1 µs, because iCloud Drive rounds it. File dates stay exact.
- A backup's name holds the date, so `backupSessionURL(for:)` also looks at names
  within that microsecond. The exact date wins. Backups are never merged. Known limit: an
  older version that only opened a read-only folder after the rounding left an empty
  backup under the new date, which hides the marks in the earlier file. That file stays.
- Two advisory locks, without and with the birth date, span the check, the replacement
  and the backup. Older versions know only the second. Waiting for them ends after a
  short time, so a busy lock can't freeze Close or Quit.
- If the drive is gone, only the backup advances, under that lock. Never create the
  missing path. If a parent was replaced, is a link, or can't be read, save neither.
- After a reconnect, a new device number is fine only if the same volume UUID and folder
  were read again. Adopt only the revision that this session may have written just
  before the drive left, never an older backup. After a failed backup rename, Retry may
  adopt that file only if it holds exactly the bytes it wanted to write.

## Identifiers

- A file's ID is its path from the opened folder, percent-encoded by
  `FolderScanner.scannerURL`. The reader, the merge and predicted names use the same
  helper. Never build an ID with Swift's `URL(fileURLWithFileSystemRepresentation:)`,
  which writes `;` differently. Versions 1.7 to 1.14 did; their `;` still reads and
  becomes `%3B`.
- One file can get two IDs that differ only in Unicode form: `é` as one character, or as
  `e` and an accent. A link, other capitalization, `/private/tmp` in the opened path or a
  copy on another volume can do that. Never change how IDs are spelled, because saved ones
  would be lost.
- So an opening respells saved names and recovery records as scanned
  (`SessionFile.respellingNames`), only if a name isn't found and the folder and the
  session each hold one form. Two files, one per form, stay separate. Sessions of other
  folders match either form on the same physical file.
- Where 1.15 or earlier saved both forms for one file, the older marks come back only once
  the file is listed in the older spelling. That entry then becomes history, but an equal
  date never restores its Yes or No, because it may belong to another file.
- Names that aren't valid UTF-8 never enter a snapshot.

## Old sessions

- Keep every format readable. 1 has one entry per pair, 2 one per file, 3 exact paths, 4
  file identity, 5 stars and colors, 6 the original parent folder, 7 fingerprints and
  recovery history. Raise the format when older versions would drop something; they
  refuse a newer one.
- From format 4 on, a replaced file can't inherit a mark by its name. A missing file
  keeps its entry, and a file that returns gets its mark back.
- Formats 1 to 3 move up by themselves only if every saved name exists. A sidecar that
  records another path needs **Open Anyway** for that exact revision. Missing names or a
  backup without an owner need a confirmation before any save.
- Only **Open Folder and Forget Missing Items** drops missing entries. Closing and
  quitting leave old sidecars and backups as they are, byte for byte.
- Read a backup under an old path name only if neither current copy exists.

## Marks of changed files

- `SessionRecoveryPolicy` decides without asking. Louppe never lists old marks for a
  person to check.
- Same name and exact modification date means an app rewrote details inside the file, so
  all marks stay. Not if another unmatched file of that type shares the date, or only a
  selection of files is open.
- A file with the same path and contents gets its marks back. With other contents, only
  stars and color follow the name. Yes and No never do, because Clean Up deletes by
  them.
- Nothing follows a name on a camera, under `DCIM`, or if the photo was taken more than
  a day after the mark, because cameras reuse names.
- Nothing recovered overwrites a newer mark, and a cleared mark stays cleared. A copy
  doesn't take over the original parent folder that Organize recorded.
- Only a full read of the file counts as proof, through one open descriptor that is
  checked before and after. Never use a sample or a picture comparison. Read only marked
  files without a fingerprint, and old entries that have one to compare.
- A fingerprint is saved only for the exact file in the snapshot. A new one is optional.
  It must not make a saved decision look unsaved, and its failure never blocks Close or
  Quit.
- Apply a batch of results in one turn: marks, counts and one sort, so that no command
  sees half of it. File operations, folder changes and Quit drop waiting results, which
  are then checked again. Never rebuild everything for each recovered file, and queue
  only files that were touched.

## Sessions of other folders

- Opening a folder merges marks that were made in its subfolders or in a parent
  (`NestedSessionMerge`). Per field the newest date wins. On a tie the opened folder
  wins, then the folder closest to the file. Entries without a date don't count.
- Read them through the folder held open, by the same rules and size limit as the
  folder's own sidecar. Only format 4 and later, files whose identity still matches and
  marks with a date take part. Recovery history never does.
- Other sidecars are read and never written.
- Read a parent only through a pin or recent whose bookmark resolves without a prompt or
  a mount, on the same volume, with its access started. Otherwise macOS would ask for
  permission. Reach the opened folder from there without following links, and check its
  identity first.
- No merge for Apple Photos, Open as New Session, or a session that still needs a
  confirmation.
- If the folder can't be written, merged marks stay in memory and don't make Quit
  complain.

## Check

- `Scripts/test.sh --filter 'Session|Decision|Selection|Projection|Search|YearFilter|CleanUpAvailability|DurableFileIO|ReleaseUpgrade'`
- Speed of marks, saves and filters:
  `LOUPPE_SPEED_FILTER=LouppeSpeedSession Tests/run_speed_tests.sh` and the `mark` and
  `filter` paths of the feel tests, before and after.
