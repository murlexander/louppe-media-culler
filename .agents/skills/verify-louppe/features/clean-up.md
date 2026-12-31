# Clean Up

A user sends rejected items to the macOS Trash. Clean Up offers Trash No…, Trash No + Unmarked…, Trash Selected… and Trash Paired JPEGs… or RAWs…, confirms with counts, and ⌘Z restores the batch while the session stays open. While files move, a glass progress panel locks the window; Clean Up shows no result panel afterwards. Marking No never trashes anything.

## Sub-features

- `cleanup-no` trashes items marked No after a confirmation.
- `cleanup-no-unmarked` trashes No and Unmarked items, with both counts in the confirmation.
- `cleanup-scope` limits Clean Up to All Media, Filtered or Selected.
- `cleanup-undo` restores the trashed batch with ⌘Z.
- `cleanup-selection` trashes the selection with ⌘⌫ and no dialog.
- `cleanup-photos` deletes from an opened Apple Photos review into Recently Deleted, after a confirmation that counts what is left out. A burst goes only as a whole. There is no Undo, and ⌘⌫ asks first.

## How to get to it (user POV)

- The toolbar's `Clean Up` menu (trash icon).
- File, then Clean Up, then Trash No… or Trash No + Unmarked….
- ⌘⌫ for the selection.
- The Command Palette.

## Driving it with verify.sh

Preconditions:

- A fresh launch. At least one item is marked No, which needs tier C.

Tier A:

- **Files on disk.** Run `verify.sh record cleanup-before`. All `verify-NN.jpg` files are in the media folder and none are in the Trash listing.

Tier B:

- **Safety and availability.** Run `Scripts/test.sh --filter 'CleanUpWorkerSafetyTests|CleanUpAvailabilityTests'`. Both pass.
- **Confirmation.** Run `Scripts/capture_ui.sh --topic verify dialog-clean-up`. The dialog shows separate No and Unmarked counts and a `Trash` button.
- **Progress.** Run `Scripts/capture_ui.sh --topic verify panel-clean-up-progress`. The glass progress panel sits over the locked window.
- **Apple Photos.** Run `Scripts/test.sh --filter PhotosOrganizationSessionTests`, then `Scripts/capture_ui.sh --topic verify 'dialog-photos-delete*'`. The pictures show the menu and the confirmation for a made-up library, laid out as a page.

Tier C (handover):

- **Mark.** Run `verify.sh press d` on `VERIFY 01` and `VERIFY 02`.
- **Trash.** Choose File, then Clean Up, then Trash No… through Accessibility, then `Trash` in the dialog. Run `verify.sh shot cleanup-after` and `verify.sh record cleanup-after`. The toolbar count drops by two, `verify-01.jpg` and `verify-02.jpg` leave the media listing and appear in the Trash listing.
- **Undo.** Run `verify.sh press z --command`, then `verify.sh record cleanup-undo`. Both files return to the media folder.

## Gotchas

- Never try `cleanup-photos` in the real app. This Mac’s Photos library is Alex’s own and syncs to his other devices. Only he deletes there.
- Clean Up moves the generated files to Alex's real Trash. Restore them with ⌘Z before cleanup. Never empty the Trash.
- The confirmation is destructive. Click `Trash` by name, never with Return on an unknown default button.
- Without Full Disk Access the Trash listing reads "unreadable". Prove the move from the media listing and check Finder's Trash during the handover.
