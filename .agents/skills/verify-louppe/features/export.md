# Export

A user copies chosen items to another folder. Export starts with Keepers (Yes), or All selected when items are selected, shows the matching count, and copies after the user chooses a destination. Copy is the default. Move and Metadata (XMP) are separate modes.

## Sub-features

- `export-open` opens the Export sheet with E, ⌘E, the toolbar or File, then Export….
- `export-scope` shows Keepers (Yes), 4–5 stars, All selected and the other scopes with their counts.
- `export-copy` copies originals and leaves the source unchanged.
- `export-progress`: checking the folder, checking XMP sidecars, preparing a routed Copy, Copy, Move and Metadata (XMP) show a sheet with the size and layout of Clean Up's progress panel (316 points wide, no title or button row): the centered headline, the bar (moving until the step knows its total), a round ✕ beside the bar that stops or cancels the step (Copy asks "Stop copying?" first; Move has no ✕), the count and centered notes. The sheet keeps its own opaque surface; Clean Up's panel is glass.
- `export-result`: a clean Copy or Move closes the sheet and shows the session's status panel (title, counts and destination, Show in Finder, and the ✕ Close every status panel has). It appears once the sheet has closed and closes itself after about 6 seconds unless the pointer rests on it or one of its buttons has keyboard focus (never by itself while VoiceOver runs), and when Export reopens, another file operation starts or the session leaves its folder or reloads it. Results with problems, stopped copies, recovery and Copy or Move with XMP stay in the sheet, which hugs its content; so do Metadata (XMP) results and failures, whose OK returns to setup.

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

- **Copy safety.** Run `Scripts/test.sh --filter 'ExportWorkerSafetyTests|ExportSheetPresentationTests|ExportPreflightTests'`. All pass.
- **Result and sheet size.** Run `Scripts/test.sh --filter 'ExportCompletionPanelTests|OperationSheetSizingTests'`. All pass. `OperationSheetSizingTests` presents real, invisible sheets on an offscreen window and checks the sheet window's height after each step.
- **Sheet and panel states.** Run `Scripts/capture_ui.sh --topic verify sheet-export sheet-export-xmp-preparing sheet-export-routing-preparing sheet-export-result panel-export-progress panel-export-copy-stopping panel-xmp-publishing`. Checks are inline rows in the setup; Copy, Move and writing sidecars run in the glass panel.
- **Progress ✕ and handoff.** Run `Scripts/test.sh --filter 'OperationProgressPanelTests|SheetConsistencyTests|ExportPanelHandoffTests'`. All pass: real clicks and Escape on the ✕, its place beside the bar in LTR and RTL, the same size and layout as Clean Up's panel, no ✕ on Move, "Stop copying?" at Root, and a result with problems reopening the sheet after the panel.
- **Sheet lines.** Run `Scripts/test.sh --filter SheetConsistencyTests`. `testSheetRulesShowOnlyWhereContentIsScrolledUnder` passes: a sheet at rest has no hairline, and one shows under the header or above the actions only while content is scrolled under that edge, in the scrolling, fitted and grouped layouts.
- **Result panel.** Run `Scripts/capture_ui.sh --topic verify --pair panel-export-complete panel-clean-up-progress`. Offscreen captures draw the glass as a plain surface.

Tier C (handover):

- **Mark keepers.** Run `verify.sh press f` on `VERIFY 01` and `VERIFY 02`.
- **Open.** Run `verify.sh press e`. The Export sheet shows Keepers (Yes) with a count of 2. Run `verify.sh shot export-sheet`.
- **Copy.** Choose `Choose Destination…`, press ⌘⇧G in the panel, enter `/private/tmp/louppe-verify/export` and confirm. Within 6 seconds run `verify.sh shot export-result`: the sheet has closed and the status panel shows `Export complete` and `2 files copied to export`. Run `verify.sh record export-after`. The export listing holds `verify-01.jpg` and `verify-02.jpg`, and the media listing still holds all originals.

## Gotchas

- Never pick Move for a proof unless the change concerns Move. It transfers originals and can't be undone.
- Choose only `/private/tmp/louppe-verify/export` as the destination. The Open panel may start in one of Alex's folders.
- A count of 0 disables the copy. Mark Yes first.
