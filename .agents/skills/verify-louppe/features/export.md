# Export

A user copies chosen items to another folder. Export starts with Keepers (Yes), or All Selected when items are selected, shows the matching count, and copies after the user chooses a destination. Copy is the default. Move and Metadata (XMP) are separate modes.

## Sub-features

- `export-open` opens the Export sheet with E, ⌘E, the toolbar or File, then Export….
- `export-scope` shows Keepers (Yes), 4–5 Stars, All Selected and the other scopes with their counts.
- `export-share`: Share… beside Choose Destination sends the originals. With a RAW+JPEG pair it is a menu, JPEG Only… or RAW + JPEG…, as in the File and context menus.
- `export-copy` copies originals and leaves the source unchanged.
- `export-progress`: checking the folder, checking XMP sidecars and preparing a routed Copy show inline in the setup sheet's action row (spinner, status, Cancel or Stop Checking, the primary action disabled and the setup frozen). Copy, Move and Metadata (XMP) writing close the sheet and run in the glass progress panel over the locked window, in Clean Up's layout: the centered headline, the bar (moving until the step knows its total), a round ✕ beside the bar that stops the step, the count and centered notes. Copy's ✕ asks "Stop copying?" first and that dialog owns Escape; Move has no ✕.
- `export-photos`: in an Apple Photos review the sheet has no mode, routing, sidecars or Share. It says that edits made in Photos are left out, and offers Download from iCloud if that was off when it opened.
- `export-result`: a clean Copy or Move shows the session's status panel (title, counts and destination, Show in Finder, and the ✕ Close every status panel has). It appears once the panel has gone and closes itself after about 6 seconds unless the pointer rests on it or one of its buttons has keyboard focus (never by itself while VoiceOver runs), and when Export reopens, another file operation starts or the session leaves its folder or reloads it. A clean Metadata (XMP) run shows the same status panel with its title and one count line. Results with problems, stopped copies, recovery, Copy or Move with XMP, and Metadata (XMP) runs with problems reopen the Export sheet after the panel, once recovery and its alert are done; it hugs its content and stays up through the refresh that follows recovery. After recovery it says whether recovery finished or files need attention.

## How to get to it (user POV)

- The toolbar's `Export` button.
- E or ⌘E.
- File, then Export….
- The Command Palette.

## Driving it with verify.sh

Preconditions:

- A fresh launch. At least one item is marked Yes, which needs tier C. `/private/tmp/louppe-verify/export` is empty.

Tier A:

- **Destination empty.** Run `verify.sh record export-before`. The export listing is empty.

Tier B:

- **Copy safety.** Run `Scripts/test.sh --filter 'ExportWorkerSafetyTests|ExportPreflightTests'`. All pass.
- **Result.** Run `Scripts/test.sh --filter ExportCompletionPanelTests`. It passes: only a clean Copy or Move without sidecars closes the sheet and becomes a panel.
- **Sheet and panel states.** Run `Scripts/capture_ui.sh --topic verify sheet-export sheet-export-pairs sheet-export-xmp-preparing sheet-export-routing-preparing sheet-export-result panel-export-progress panel-export-copy-stopping panel-xmp-publishing panel-xmp-complete`. Checks are inline rows in the setup; Copy, Move and writing sidecars run in the glass panel.
- **Apple Photos.** Run `Scripts/capture_ui.sh --topic verify 'sheet-export-photos*' panel-photos-copy-progress`. The switch appears only in the picture with downloads off.
- **Progress ✕ and handoff.** Run `Scripts/test.sh --filter 'OperationProgressPanelTests|ExportPanelHandoffTests|ExportResultLifecycleTests'`. All pass: the ✕ and Escape in every panel, no ✕ on Move, "Stop copying?" at Root, a result with problems reopening the sheet after the panel, and a result staying up through recovery's refresh and retiring with a lost session.
- **Result panel.** Run `Scripts/capture_ui.sh --topic verify --pair panel-export-complete panel-clean-up-progress`. Offscreen captures draw the glass as a plain surface.

Tier C (handover):

- **Mark keepers.** Run `verify.sh press f` on `VERIFY 01` and `VERIFY 02`.
- **Open.** Run `verify.sh press e`. The Export sheet shows Keepers (Yes) with a count of 2. Run `verify.sh shot export-sheet`.
- **Copy.** Choose `Choose Destination…`, press ⌘⇧G in the panel, enter `/private/tmp/louppe-verify/export` and confirm. Within 6 seconds run `verify.sh shot export-result`: the sheet has closed and the status panel shows `Export complete` and `2 files copied to export`. Run `verify.sh record export-after`. The export listing holds `verify-01.jpg` and `verify-02.jpg`, and the media listing still holds all originals.

## Gotchas

- Never pick Move for a proof unless the change concerns Move. It transfers originals and can't be undone.
- Choose only `/private/tmp/louppe-verify/export` as the destination. The Open panel may start in one of Alex's folders.
- A count of 0 disables the copy. Mark Yes first.
