# Rename and Organize

A user renames files (Rename Files… or the Info pencil) or organizes the source folder into new folders. Both preview, then move originals after confirmation. A clean result from the Rename or Organize sheet closes it and shows a status panel over the session with the count, the ⌘Z reminder, Undo and Close (a rename from the Info pencil has no sheet and shows no panel; ⌘Z still restores it); it stays until closed, shows "Refreshing the session…" while the folder reloads, and a restore shows its own panel with Close only. Once the files start to move, the sheet closes and a glass progress panel locks the window until the job ends (Undo's restore has no sheet; the pencil's rename has no panel). A result with problems opens its own sheet after the panel, after any recovery and its alert.

## Sub-features

- `rename-run` renames the chosen files and keeps their decisions.
- `organize-run` moves media into the planned folders.
- `source-result` shows the clean result panel or the problem sheet.
- `source-undo` restores names or folders with Undo in the panel or ⌘Z.

## How to get to it (user POV)

- File, then Rename Files… or Organize Source Folder….
- The Info panel's filename pencil (single file; no sheet, so no result panel).
- Info's `Rename Files…` button, shown while several items are selected; it opens the Rename sheet.
- The Command Palette.

## Driving it with verify.sh

Preconditions:

- A fresh launch. Tier C needs Alex's handover; these commands move the disposable originals.

Tier B:

- **Result routing and lifecycle.** Run `Scripts/test.sh --filter 'SourceOperationPanelTests|SourceOrganizationTests'`. All pass: a real Rename in an invisible sheet closes it, shows one announced panel that survives the refresh, and Undo replaces it with the restore's panel. A problem sheet begins only on a window with no sheet, after recovery and its alert, with the window locked throughout.
- **Panels.** Run `Scripts/capture_ui.sh --topic verify --pair panel-rename-complete panel-export-complete` and `Scripts/capture_ui.sh --topic verify panel-organize-refreshing panel-restore-complete panel-rename-progress panel-organize-progress sheet-rename-result sheet-organize-result`. Offscreen captures draw the glass as a plain surface.

Tier C (handover):

- **Rename.** Select `verify-01.jpg`, choose File, then Rename Files…, enter a custom name and confirm. Run `verify.sh shot rename-result`: the sheet has closed and the panel reads `Files renamed`. Run `verify.sh record rename-after`.
- **Undo.** Press ⌘Z or the panel's Undo. Run `verify.sh shot rename-restored`: the panel reads `Previous filenames restored`. Run `verify.sh record rename-restored`.

## Gotchas

- The panel stays until Close; leaving it up between recipes is harmless, but reopening Rename or Organize clears it.
- Undo in the panel needs the folder refresh to finish first, and shows only while the rename or organize is the next ⌘Z step: rating a photo afterwards, or reloading the folder, hides it.
