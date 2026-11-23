# Export

A user copies chosen items to another folder. Export starts with Keepers (Yes), or All selected when items are selected, shows the matching count, and copies after the user chooses a destination. Copy is the default. Move and Metadata (XMP) are separate modes.

## Sub-features

- `export-open` opens the Export sheet with E, ⌘E, the toolbar or File, then Export….
- `export-scope` shows Keepers (Yes), 4–5 stars, All selected and the other scopes with their counts.
- `export-copy` copies originals and leaves the source unchanged.
- `export-result` shows the result with the destination.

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
- **Sheet states.** Run `Scripts/capture_ui.sh --topic verify sheet-export sheet-export-progress sheet-export-result`.

Tier C (handover):

- **Mark keepers.** Run `verify.sh press f` on `VERIFY 01` and `VERIFY 02`.
- **Open.** Run `verify.sh press e`. The Export sheet shows Keepers (Yes) with a count of 2. Run `verify.sh shot export-sheet`.
- **Copy.** Choose `Choose Destination…`, press ⌘⇧G in the panel, enter `/private/tmp/louppe-verify/export` and confirm. Run `verify.sh shot export-result` and `verify.sh record export-after`. The export listing holds `verify-01.jpg` and `verify-02.jpg`, and the media listing still holds all originals.

## Gotchas

- Never pick Move for a proof unless the change concerns Move. It transfers originals and can't be undone.
- Choose only `/private/tmp/louppe-verify/export` as the destination. The Open panel may start in one of Alex's folders.
- A count of 0 disables the copy. Mark Yes first.
