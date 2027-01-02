# Louppe for Mac: rules for AI assistants

Native macOS photo- and video-culling app. Swift/SwiftUI, plain SwiftPM executable (**no
Xcode project**), built with full Xcode and the current macOS SDK. Read [the shared
rules](../AGENTS.md) first: they cover releases and tags, other agents, tests, text and
commits. Run every command from this folder, `mac/`.

## Entry points

Use these instead of hand-written command chains. They pin full Xcode and its SDK, keep
build products outside iCloud, keep the real exit code, and never take the user's focus.

| Task | Command |
| --- | --- |
| Toolchain, git and desktop state (read-only) | `Scripts/doctor.sh` |
| Tests | `Scripts/test.sh --filter <regex>` · `--gates` · `--full` |
| Install the local build | `Scripts/install_local.sh` |
| Screenshots of UI states | `Scripts/capture_ui.sh --topic <name> [<scenario>…]` (`--list`, `--pair A B`) |
| Live screenshots (desktop handed over) | `Scripts/capture_ui.sh --live --foreground --topic <name> [<scenario>…]` |
| Run the real app and save proof | `verify-louppe` skill (`../.agents/skills/verify-louppe/`) |
| Louppe copies on this Mac | `Scripts/list_louppe_copies.sh` (lists, never deletes) |
| Release packaging | `build_app.sh`, `Scripts/verify_release.sh`, then [Updates](Docs/UPDATES.md) and [App Store](Docs/APP_STORE.md) |

- Start with `Scripts/doctor.sh`: it reports uncommitted files, running Louppe copies,
  screen lock and permissions. Probe; don't assume from old notes.
- `--gates` runs the four suites required before **every** commit of code and every
  local install, also for unrelated UI edits. When several agents work on one change,
  the integrator runs the gates once on the integrated tree and `--full` once, and
  reuses the result when later changes touch only docs.
- Tests that activate the app or make windows key call `requireForegroundUI()` and run
  only with `--foreground`. Use it only while the owner has handed over the desktop;
  otherwise report those suites as “not run”, never as passed. New test windows go
  offscreen (−20000, −20000), as in `HotkeyTests`.
- `install_local.sh` is the only install path. It stops if Louppe is running; quit a
  background copy with `--quit-running` only after the owner agrees, and never a
  frontmost one. Its background launch on disposable media is the required “the app
  launches” check; don't open the app in the foreground for it.
- There is one installed app, `/Applications/Louppe.app`. “A separate build” means a
  branch or ZIP, never a second bundle identifier or installed copy.
- Clean up only build products this session created. Installed apps,
  `dist/release-preparation/`, media-library material and other checkouts' builds stay;
  list them with `list_louppe_copies.sh` and ask.
- Never reset preferences or window state without approval.

## What to read and run

Before changing behavior in `Sources/Louppe/<Folder>/`, read `Docs/<Folder>.md`. Each
page is short, holds required rules, and ends with the tests to run.
[Architecture](Docs/ARCHITECTURE.md) says which folder owns what.

| You change | Read | Run besides `--gates` |
| --- | --- | --- |
| Anything visible | [Design](Docs/Design.md) and the folder's page | `Scripts/capture_ui.sh`, `verify-louppe` |
| Gallery, Grid, Browser, Info, Filter | [Review](Docs/Review.md#check) | the filter on that page |
| Menus, shortcuts, Settings, translations | [App](Docs/App.md#check) | the filter on that page |
| Marks, selection, undo, saving | [Session](Docs/Session.md#check) | the filter on that page |
| Opening, scanning, pairing, pins | [Folders](Docs/Folders.md#check) | the filter on that page |
| Decoding, caches, Exif, cues, video | [Media](Docs/Media.md#check) | that filter, and photos from many cameras |
| Clean Up | [File operations](Docs/FileOperations.md#check) | `LOUPPE_REAL_TRASH=1 Scripts/test.sh --filter CleanUpWorkerSafetyTests` |
| Copy, Move, Organize, Rename, journal | [File operations](Docs/FileOperations.md#check) | `LOUPPE_CRASH_CHECK=1 Scripts/test.sh --filter CrashBoundaryTests` |
| Export, XMP | [Export](Docs/Export.md#check) | the filter on that page |
| Apple Photos | [Photos](Docs/Photos.md) | `Scripts/test.sh --filter Photos` |
| Cameras on a cable | [Cameras](Docs/Cameras.md) | `Scripts/test.sh --filter CameraFolderTests` |
| Map | [Map](Docs/Map.md) | `Scripts/test.sh --filter Map` |
| Tips, letter, usage counts | [App Store](Docs/APP_STORE.md) | its tests: `SupportAsks`, `UsageCounts`, `TipStore` |
| Something per photo, key or frame | [Speed tests](Docs/SPEED_TESTS.md) | the same run before and after |

## Invariants

- **Sidecar filename** `.louppe_session.json`. Renaming it resets saved ratings; don't
  without asking.
- **Originals are never modified or deleted, and never move without an explicit,
  confirmed command.** Export copies by default. The only sanctioned moves are Clean Up
  to the Trash, Export **Move to…**, **Organize Source Folder…** and **Rename
  Files…**/the Info pencil, each confirmed (⌘⌫ trashes the selection without a dialog;
  ⌘Z restores) and journaled ([details](Docs/FileOperations.md)). No other code path may
  move originals. Nothing hard-deletes, with one exception: a camera on a cable has no
  Trash, so Clean Up there asks first, puts a copy of each photo in the Mac's Trash, and
  then deletes it on the camera (`CameraCleanUp`). In an Apple Photos review, Clean Up
  asks first and then asks PhotoKit to move the items to Recently Deleted
  (`PhotosLibraryDeletion`). It never touches files in the library package. Never run
  it, or any test, against a real library.
- Activate `FileOperationJournal` before the first filesystem change in
  Copy/Move/Rename/Organize/Trash and supported undo. Verify exact paths and stable
  identity; never overwrite or infer ownership from a filename.
- Persistence preserves folder identity, sidecar lineage, durable writes and visible
  failure/retry behavior. Folder transitions and Quit await a safe save asynchronously;
  never hide failures or block the main thread.
- The shared `activeFileOperation` authority blocks conflicting operations and Quit.
  Unresolved recovery blocks new file mutations, not reviewing, saving, folder access,
  updates or Quit.
- Ratings belong to physical files; pairing is a projection. Preserve Mixed decisions
  and compatibility with old sessions.
- `SelectionState.itemIDs` owns selection. Empty selection means the current photo, not
  no photo. Keep `visibleIndices` valid whenever `items` changes.
- Caches and late media results follow `PhotoItem.contentRevision`, not the item's ID.
- Every reader of file content goes through `CameraFolder.readable` or `.asset`.
- Shortcuts: actions, aliases and contexts live in `ReviewShortcuts`;
  `CommandShortcuts` owns editable Command aliases; `SessionView.handleKey` owns
  routing and gates, and `SessionView`'s local monitor is the sole owner of session
  Command shortcuts (no second monitor, no duplicate menu `.keyboardShortcut`). Keep
  defaults in sync with [the user guide's table](Docs/USER_GUIDE.md#keyboard-shortcuts)
  and Help in every language.
- **Browser and Grid scroll vertically only.** Never fix sideways travel by clipping
  thumbnails or disabling scrolling ([how it works](Docs/Review.md#the-scroller)).

## Engineering approach

- Use the most modern native macOS controls, system containers and adaptive styles. Keep
  older supported macOS versions working with availability checks, and respect
  accessibility settings.
- Enums for exclusive states, pure domain logic, UI state in its owner, I/O in workers
  or actors. Reuse existing owners. Slow I/O stays off the main actor.
- Show progress immediately; report success only after the worker confirmed it. Partial
  results must match the files on disk.
- Reproduce a failure first: read errors, sidecars, journals or measurements. Use the
  existing `Logger` and `OSSignposter`; keep personal metadata private. Keep
  intentional fallbacks.
- Test with disposable files and real I/O. An interaction test sends real events to the
  rendered control; tests of helper geometry have passed while real clicks failed.
- Check uncertain APIs against the installed SDK and Apple's documentation.
- A comment says why, or a limit's reason. When behavior changes, change its page in the
  same commit.

## Reporting UI work

- Prove a user-facing change with `verify-louppe`, and update its `features/` map in
  the same commit.
- A visible change ends with screenshots, light and dark, next to the closest existing
  pane, shown before any test counts. Say that offscreen captures look inactive. Check
  popovers, sheets and glass in `--live` captures.
- One review sees the pictures before the diff, preferably by a different model. Skip a
  second one by the same model.
- What only hardware, live iCloud or VoiceOver can prove goes into
  [the backlog](../BACKLOG.md#needs-alex-or-hardware), one line each.

## Versions and releases

- `VERSION` supplies version and build. Bump both exactly once per GitHub release cycle
  (check `gh release list`): the first *commit* after a published release bumps
  `VERSION` and opens the `CHANGELOG.md` entry
  `## <MARKETING_VERSION> (<BUILD_NUMBER>) — <DATE>`; later changes fold into it. Never
  bump in uncommitted work or for a local install. Steps: [Updates §
  Release](Docs/UPDATES.md#release).
- Avoid “currently installed/published” sentences; tags, `CHANGELOG.md` and the BACKLOG
  header carry release status.
- Release verification validates the loose and archived app independently and compares
  their complete `Contents/` trees.
- `dist/` and `.build*/` are build products. `Packaging/` holds entitlements, privacy
  manifest, icon, `InfoPlist/` strings and licenses.
