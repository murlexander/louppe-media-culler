# File operations

Copy, Move, Rename, Organize, Clean Up, their undo, recovery after a crash, and handing
originals to other apps. Read this before changing anything in
`Sources/Louppe/FileOperations/`, `ExportWorker` or `CameraCleanUp`. What Export may
copy and where to is in [Export.md](Export.md).

| Subject | Type |
| --- | --- |
| Plans, checkpoints, recovery | `FileOperationJournal` |
| Write, flush, rename, folder flush | `DurableFileIO`, `BoundDirectory` |
| Copy and Move loops | `ExportWorker` |
| Trash and restore loops | `CleanUpWorker` |
| Clean Up's confirmation and menu | `SessionView` (Review), `CleanUpMenuItems`, `SessionStore.requestCleanUp` |
| Organize: plan, work, storage checks | `SourceOrganizationPlanner`, `SourceOrganizationWorker`, `SourceOrganizationStorageSafety` |
| Rename recipes | `FileRenaming` |
| Share, Open With, drag | `OriginalFilesSharer`, `OpenWithPlan`, `OriginalFileDragArm`, `SessionStore.originalFileTargets(for:)` |

## What may change an original

The commands that may are listed in [AGENTS.md](../AGENTS.md#invariants). Their limits:

- **Clean Up** uses `FileManager.trashItem` after a confirmation, never a permanent
  delete. ⌘Z restores the whole batch. ⌘⌫ trashes the selection without a dialog, as in
  Finder. It must never get a single-key shortcut.
- **Move to…** needs an explicit choice of mode and shows a warning in the dialog. Moved
  photos leave the session, and the move can't be undone.
- **Organize** moves only inside the opened folder, by its preview. It keeps old folders
  and never overwrites or renames on a collision.
- **Rename** changes only the name's stem, inside the same folder. Extension and
  contents never change. Names that start with the Mac's own date format need not sort
  by date.
- Generated hidden or package-like folder names are sanitized, and existing ones are
  refused, because a file moved into one would vanish from the next scan.

## One operation at a time

- `SessionStore.activeFileOperation` is the only authority for Clean Up, Copy, Move,
  Rename and Organize. Never add a second in-flight flag. Until the job or its rollback
  ends, it blocks ratings, selection, undo, switching folders, rescan, other jobs,
  update checks and Quit. Clean Up leaves scrolling, Info and view changes free.
- It holds the idle-sleep assertion, and so does recovery. The display may sleep.
  Closing the lid can't be blocked.
- Keep `trashItem`, `moveItem` and every other file loop off the main actor. The store
  snapshots values, the worker runs, and the store applies one result.
- Every move or restore carries a generation token, so late progress can't overwrite a
  later Undo.
- Decisions are saved before files change. Report success only after the worker has
  confirmed it, and never after a failed flush.

## What Clean Up takes

- Flush a pending search before the confirmation and before resolving the targets, so
  both use the text on screen.
- With RAW and JPEG separate, each file is judged by its own row and never by its
  partner's. Together they share one row. Counts, menus and the worker use the same
  test.
- A pair with two different decisions is Mixed, and Clean Up by rating leaves it alone.
- The running counters only enable menus. Confirmation, Trash and Undo resolve the files
  again and never use them to choose.

## The journal

- Activate a `FileOperationJournal` before the first change on disk, in every operation
  and in its undo. Each file then advances its own record, so a batch costs O(n) and
  never rewrites the whole plan.
- One exclusive lock on the Operations folder spans a worker's or a recovery's life.
  Under it, refuse new work until older active journals are settled.
- Plans hold exact file-system bytes. Never pass them through Swift string
  normalization: a changed byte names another file. Keep versions 1 to 4 readable, each
  with its own recovery rules.
- Accept a plan only if every path is absolute, canonical and different from all others,
  also after resolving aliases; no target is a source or a file the job owns; no path
  enters the journal's own folder; and reserved names match the operation and step.
  Otherwise the journal stays, for a retry.
- Journal media must be regular files. Open them with `O_NONBLOCK` before the type
  check, or a pipe blocks the worker.
- Copy may read two hard links to one file. Move, Clean Up and Trash undo refuse a file
  with more than one link, because a rename changes what the other link sees.
- Errors while listing journals mean “recovery needed”, never “nothing there”.
- **Keep Files As They Are** renames only a journal with Louppe's own name and ID to
  `.forgotten`. It keeps the record and all media, and refuses any other file.

## Whose file is it

- Identity is volume, inode, size, birth and modification time. Check it right before
  each rename or removal. Never infer ownership from a name, and never overwrite.
- A volume's UUID replaces its device number and mount path, which change when a drive
  is connected again.
- A source must also match its inode change time. A copy Louppe made need not, because
  macOS adds provenance data to it later. Clean Up ignores that time when it compares
  with the scan, then plans with the current identity. A pair member that stays must
  match exactly.
- Copy checks the opened file against the journal before and after reading. A check by
  path doesn't prove which bytes were read.
- Record the identity of a partial copy before removing it, and remove only that inode,
  always under the journal's temporary name. A copy that already has its final name
  moves back there first. Never delete an unrecorded partial by name. A complete copy
  without a `staged` record is published only after its source was checked again and
  every byte compared.
- Another app can take a final name before Louppe's rename. A file there with a
  different inode is that app's and is never touched. Without a recorded identity or a
  temporary to compare with, the file stays unresolved. So does a file that replaced a
  completed one.
- Undo of Rename and Organize uses the identities the worker confirmed. Reading them
  again later could adopt a stranger's file.
- `captureIdentity(at:)` looks up the volume on each call. Only opening may use the
  cached form.
- Operations hold source, temporary and target folders open and work relative to them,
  so a swapped folder stops the job and never redirects it. Organize refuses a symbolic
  link at every level.
- ExFAT has no exclusive rename, so there Organize, Rename and recovery work by path
  with identity checks. A folder swapped in that moment can put a stranger's file into
  the reserved temporary. Recovery leaves it unresolved and the original stays intact.
  Check the devices before every move and the identity after it, and accept only the
  error that says folder flushes aren't supported. Reproduce a risk before widening this
  path.

## Order on disk

- Order: plan, activation, `started` record, temporary, `staged` record, final name,
  commit, retirement. Each step is durable before the next relies on it.
- On APFS the plan and its `committed` marker only stay ahead, by a barrier, of the
  rename that follows. That rename's full flush covers both.
- `DurableFileIO.syncTogether` covers two items that follow each other with a barrier
  and one full flush. Use it only on one APFS volume; elsewhere each gets its own full
  flush. A real error stops the job. ExFAT returns success for calls it doesn't support,
  so success alone proves nothing.
- Copy, Move, Rename, Organize and undo work in batches when the journal, originals and
  destination are all on APFS. All but Copy also need an internal drive and one volume
  (a disk image or an unknown answer doesn't count), so that pulling a drive leaves at
  most one hidden original. Cameras, ExFAT, other volumes, and moves of photos with XMP
  go one file at a time.
- In a batch, a phase runs for every file and one full flush ends it. Never let the
  `staged` records share the temporaries' flush: a record could land before the bytes
  it vouches for, and recovery doesn't compare a staged file's bytes. Records get their
  final name only after a barrier, so a name never shows torn contents.
- A failed file takes back only its own photo. A failure that ends the job also takes
  back the photos behind it, newest first. Stop finishes photos already copied and rolls
  back the one it interrupts.
- If a folder was moved in Finder meanwhile, `BoundDirectory.takeBack` returns
  originals through the folders held open and writes `rolledBack`.
- A rename across folders flushes the destination first. Two names can be recovered,
  none can't.
- A rename uses `renamex_np(RENAME_EXCL)` or `renameatx_np`. It fails across volumes
  and must not fall back to copy and delete. Moving between drives needs its own copy,
  verify and delete transaction with recovery tests first.

## Copies

- On one APFS volume Copy clones the opened, verified source. Nothing reads the blocks,
  so an unreadable one goes unnoticed, as in Finder. Stop takes effect right after the
  clone. Any flag except hidden, or a refusal, takes the byte copy.
- A copy of a locked photo is locked last, after the whole photo is published, because
  macOS won't rename a locked file. Rollback unlocks only the recorded copy
  (`setLock`). Never unlock an original: Move, Rename and Organize refuse it.
- After a drive drops out, Copy waits at most 60 awake seconds for the same source and
  retries once, only if its temporary is absent. Never retry over a partial.

## Recovery

- Only `LouppeApp` turns on recovery at launch. Tests use disposable journals and must
  never see a photographer's operations.
- Recovery goes by identity. What it can't prove stays as it is, with the journal kept
  for a retry.
- Completed Copy and Move items stay at the destination. An incomplete pair of a Move
  rolls back as one. Recovery of a Copy settles each file on its own, so after a crash
  one half of a pair can be there without the other. Verified copies stay even when the
  source drive is gone, and are published only by an exclusive rename to the planned
  path.
- If another app has the final name, a moved original goes home, and a finished copy is
  removed only while its original is exact. Otherwise both files stay, with the journal.
- A move already taken back still flushes both folders before its journal goes. If the
  destination folder is gone, flush the nearest one that exists.
- Trash recovery goes forward: only Undo in the session restores. macOS owns the Trash's
  durability, so opening or flushing `.Trash` must never be required. A pair half in
  the Trash is a notice, not a block. If Undo restores only part, keep the restored
  files, rescan and say so. Never move them back.
- Active recovery excludes new work. An unresolved journal blocks only new Copy, Move,
  Rename, Organize, Clean Up and Trash undo. Review, ratings, saving, folders, updates
  and Quit go on.
- Suggest connecting a drive only if that drive was reported missing. Rescan only the
  open folder that recovery changed.

## XMP beside a moved photo

- RAW, JPEG and the XMP they share move as one group and roll back as one.
- A packet that several photos share moves once, and only when every possible owner is
  scanned, chosen, keeps its name and goes to the same folder. Otherwise the plan is
  blocked. `.acr` files block Rename and stay untouched in Organize.
- Organize needs complete ownership only for the packets it moves. Hidden photos with
  the same stem but no shared packet don't block it.
- Publish a complete packet left by a crash only if its digest is exact. Remove an
  incomplete one only if its inode was recorded.
- Retire a source packet only after all of its family is complete, and look for new
  owners again right before. A new owner keeps the packet or gets it back. A missing
  parent folder has no owners; an unreadable one leaves recovery waiting.

## Organize and Rename

- A target that exists, two sources with one target, or an unsafe name blocks the whole
  plan. There are no suffixes, with one exception: Rename numbers the names its own
  recipe makes equal while Sequence is off, and reserves the shortened names and their
  XMP names too. Previews run off the main actor and can be cancelled.
- Organize reads the original parent folder from the session (format 6), so a second
  Organize never nests the first one's folders.
- Before moving on ExFAT, warn about the weaker guarantees and prove with two files of
  Louppe's own that a rename refuses an occupied name and keeps the inode.
- Rename reserves the folder plus stem as well as the name, or an unrelated RAW and JPEG
  would become a pair on the next scan.
- Undo is a journaled move followed by a rescan. It never removes folders.

## Handing originals to other apps

- Share, Open With and drag take their files from `originalFileTargets(for:)`: the
  selection if it holds the clicked item, else that item. They never run for Apple
  Photos or a camera, where no file exists on the Mac.
- Menus must answer in constant time (`canHandOffOriginals(_:)`). Whether a file exists
  and is still the scanned one is checked off the main actor when acting; a replaced
  file counts as missing.
- A drag offers only `.copy`, whatever the modifier keys, or Finder could move an
  original. `RootView`'s drop refuses Louppe's own drag. A mouse-down reads no file.
- Louppe's read access lasts until the share, drag or request ends.
- More than `OpenWithPlan.confirmationLimit` files ask first, then plan again.

## Check

- Anything here:
  `Scripts/test.sh --filter 'FileOperation|ExportWorker|TransferDurability|CleanUp|SourceO|FileRenaming|RecoveryGating|DurableFileIO'`
- Copy, Move, Organize or the journal:
  `LOUPPE_CRASH_CHECK=1 Scripts/test.sh --filter CrashBoundaryTests`. It kills a real
  process before each flush and then recovers.
- Clean Up: `LOUPPE_REAL_TRASH=1 Scripts/test.sh --filter CleanUpWorkerSafetyTests`. It
  puts two disposable files in the real Trash and back.
- Share, Open With, drag: `Scripts/test.sh --filter 'OpenWith|OriginalFile'`
- Volume identity: `python3 Tests/run_file_volume_remount_check.py` uses disposable
  disk images.

Use disposable files only, never photos that exist nowhere else.
