# Open a folder

A user opens a folder of photos and videos. Louppe lists every item, shows the first one in Gallery with the Browser strip and Info, and saves `.louppe_session.json` in that folder so decisions persist.

## Sub-features

- `open-launch` opens the folder passed at launch and shows Gallery.
- `open-scan` lists every supported file, photos and video, in the Browser and the toolbar count.
- `open-sidecar` creates `.louppe_session.json` with one Unmarked entry per file.
- `open-relaunch` reopens the same folder with its saved decisions.

## How to get to it (user POV)

- Launch with `-openFolder <folder>`, the documented launch argument.
- Choose a folder on Welcome, or press ⌘O and pick one in the Open panel.
- Drop a folder on the Dock icon or the main window.
- In Finder, select a folder and choose Services, then Open in Louppe.

## Driving it with verify.sh

Preconditions:

- No Louppe is running (`verify.sh doctor`).

Tier A:

- **Launch.** Run `verify.sh launch --video`. It prints `verify: ready: pid … (Opening ready logged), window …`, or names a fresh sidecar when the log is unavailable.
- **First view.** Run `verify.sh shot open-folder-gallery`. The screenshot shows the folder name `media` in the toolbar, “Item 1 of 9 · 0 Yes”, “Saved”, `VERIFY 01` large in Gallery, eight thumbnails and a video tile with its duration in the Browser, and `verify-01.jpg` in Info.
- **Saved session.** Run `verify.sh record open-folder`. In `open-folder-sidecar.json`, `entries` has eight `verify-NN.jpg` entries and `verify-video.mov`, each with `"rating": "undecided"`, and `version` is 7.
- **Relaunch.** Run `verify.sh quit`, then `verify.sh launch --reuse`, then `verify.sh record open-folder-relaunch`. The sidecar keeps the same entries. The relaunch is ready only after the new PID opens the folder; the old sidecar doesn't count.

Tier B:

- **Opening states.** Run `Scripts/test.sh --filter 'FolderOpeningTests|InstantOpeningTests'` and `Scripts/capture_ui.sh --topic verify session-opening welcome-recent`.

Tier C (handover):

- **Welcome and Open panel.** Quit, then open Louppe from the Dock, choose a folder on Welcome and pick `/private/tmp/louppe-verify/media` with ⌘⇧G in the Open panel. The same Gallery appears.

## Gotchas

- `-openFolder` skips Welcome, the Open panel and Finder's `public.folder` route. Report those entry points separately.
- The background launch keeps the folder out of Recents, so Welcome won't list it afterward.
- With Stage Manager on, the window can land in the strip after any launch, and `shot` fails (SKILL.md Gotchas). Use the sidecar as proof.
- Item order and the date header follow file dates. Generated files share today's date.
