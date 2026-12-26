# Open a folder

A user opens a folder of photos and videos. Louppe lists every item, shows the first one in Gallery with the Browser strip and Info, and saves `.louppe_session.json` in that folder so decisions persist.

## Sub-features

- `open-launch` opens the folder passed at launch and shows Gallery.
- `open-scan` lists every supported file, photos and video, in the Browser and the toolbar count.
- `open-sidecar` creates `.louppe_session.json` with one Unmarked entry per file.
- `open-relaunch` reopens the same folder with its saved decisions.
- `open-selection` opens only the files selected in Finder and saves their decisions in their folder's sidecar. File → Open Whole Folder opens the rest.
- `open-remembered-folder` opens a large archive on the folder last selected in it, read-only, at the photo and scroll position you left. Until Ready, the Folders pane shows only the path to that folder (or a disabled "All Media › folder" row when Folders is hidden), and the toolbar says marking starts when checking finishes.
- `open-left-out-folder` opens a card that holds a folder, photo or video whose name macOS can't read, and keeps a notice on screen that names it.

## How to get to it (user POV)

- Launch with `-openFolder <folder>`, the documented launch argument.
- Choose a folder on Welcome, or press ⌘O and pick one in the Open panel.
- Drop a folder on the Dock icon or the main window.
- In Finder, select a folder and choose Services, then Open in Louppe.
- In Finder, select several files of one folder and choose Open With, then Louppe.

## Driving it with verify.sh

Preconditions:

- No Louppe is running (`verify.sh doctor`).

Tier A:

- **Launch.** Run `verify.sh launch --video`. It prints `verify: ready: pid … (Opening ready logged), window …`, or names a fresh sidecar when the log is unavailable.
- **First view.** Run `verify.sh shot open-folder-gallery`. The screenshot shows the folder name `media` in the toolbar, “Item 1 of 9 · 0 Yes”, “Saved”, `VERIFY 01` large in Gallery, eight thumbnails and a video tile with its duration in the Browser, and `verify-01.jpg` in Info.
- **Saved session.** Run `verify.sh record open-folder`. In `open-folder-sidecar.json`, `entries` has eight `verify-NN.jpg` entries and `verify-video.mov`, each with `"rating": "undecided"`, and `version` is 7.
- **Relaunch.** Run `verify.sh quit`, then `verify.sh launch --reuse`, then `verify.sh record open-folder-relaunch`. The sidecar keeps the same entries. The relaunch is ready only after the new PID opens the folder; the old sidecar doesn't count.

Tier B:

- **Opening states.** Run `Scripts/test.sh --filter 'FolderOpeningTests|InstantOpeningTests|OpeningFolderScopeTests'` and `Scripts/capture_ui.sh --topic verify session-opening session-opening-folder session-opening-folder-narrow welcome-recent`. Nothing may move at Ready: compare `--pair session-opening-folder session-ready-folder` (also `-gallery` and `-breadcrumb`).
- **Remembered folder.** `OpeningFolderScopeTests` covers the scope, pairs across folders, empty, renamed and replaced folders, late results after Close, Rescan or a new open, a root replaced during the lookup, stale cached starting points, the unchanged viewport at Ready, reopening after a failed opening, and the Ready handoff. For timing on a disposable exFAT image, see `LouppeSpeedFolderFirstOpeningTests` (Docs/PERFORMANCE.md).
- **Camera.** Run `Scripts/test.sh --filter CameraFolderTests` and `Scripts/capture_ui.sh --topic verify welcome-camera welcome-camera-unopened panel-camera-opening session-camera session-camera-reading sheet-export-camera`. In the Command Palette, Share, Rename, Organize, Open with and Review Exact Duplicates are gray and give the reason. With a camera on the cable, `LOUPPE_REAL_CAMERA=1` also opens it and shows six photos; it only reads the camera. Never test Clean Up on a camera without Alex's yes.
- **Slow connection.** Run `Scripts/test.sh --filter 'ConnectionSpeedTests|ConnectedDrivesTests'`. A USB 3 camera or drive on a USB 2 cable (`ioreg -p IOUSB -l`: `UsbLinkSpeed` 480000000, `bcdUSB` 528 or more) shows “Slow connection” on its Welcome row, and its tooltip names the cable that helps.
- **Left-out folder.** Run `Scripts/test.sh --filter UndecodableFolderNameTests` (it attaches its own small FAT image and skips that test, with the reason, where `hdiutil` can't) and `Scripts/capture_ui.sh --topic verify 'session-left-out-*'`. The notice names the first folder (or the first file when no folder is left out), counts the rest and has no ✕. The same suite covers older decisions that may be inside such a folder: the prompt offers only Close Folder. `welcome-left-out-decisions` captures the message on Welcome; `dialog-left-out-decisions` shows the prompt only with `--live`.

- **Selected files.** Run `Scripts/test.sh --filter 'FileSelectionTests|FolderOpeningTests'`. File → Open Whole Folder and the Command Palette open the rest of the folder.
- **Recent folders and pins.** Run `Scripts/test.sh --filter 'BackgroundLaunchRecentsTests|PinnedFolderTests|SecurityScopedAccessTests'`. A recent folder on a drive that isn't connected is hidden and comes back with the drive; a pin that doesn't answer holds only its own row.

Tier C (handover):

- **Welcome and Open panel.** Quit, then open Louppe from the Dock, choose a folder on Welcome and pick `/private/tmp/louppe-verify/media` with ⌘⇧G in the Open panel. The same Gallery appears.

## Gotchas

- The remembered-folder opening needs a preview: a reopened folder of at most 3,000 files with a warm index goes straight to Ready, so prove it with the tests and captures above.

- `-openFolder` skips Welcome, the Open panel and Finder's `public.folder` route. Report those entry points separately.
- The background launch keeps the folder out of Recents, so Welcome won't list it afterward.
- With Stage Manager on, the window can land in the strip after any launch, and `shot` fails (SKILL.md Gotchas). Use the sidecar as proof.
- Item order and the date header follow file dates. Generated files share today's date.
