# Decisions, stars and labels

A user marks each item Yes with F or No with D, gives 0 to 5 stars with the number keys and sets a color label. Pressing the same decision again makes the item Unmarked. Louppe saves every change to `.louppe_session.json` at once, and ⌘Z or Z undoes it.

## Sub-features

- `decide-yes` marks Yes with F and advances when Review settings say so.
- `decide-no` marks No with D. No never trashes files.
- `decide-toggle` makes an item Unmarked when the same key is pressed again.
- `decide-stars` sets 1 to 5 stars and clears them with 0, without changing the decision.
- `decide-label` sets a color label from Info's Color label menu.
- `decide-undo` undoes the latest change with Z or ⌘Z.
- `decide-saved` writes each change to the sidecar.

## How to get to it (user POV)

- Keys F, D, 0 to 5, Z and ⌘Z while the session window is active.
- The decision circle and the star row in Info, and Info's Color label menu.
- Edit, then Clear All Decisions… (R) and Clear Stars and Labels….
- The Command Palette (⌘K).

## Driving it with verify.sh

Preconditions:

- A fresh launch. Every item is Unmarked with no stars.

Tier A:

- **Start state.** Run `verify.sh record decisions-before`. Every entry has `"rating": "undecided"` and no `stars` or `colorLabel`.
- Louppe ignores keys while it is in the background, so tier A can't change a decision.

Tier B:

- **Key routing.** Run `Scripts/test.sh --filter 'HotkeyTests|DecisionToggleTests'`. Both pass. `HotkeyTests` delivers real key events to the production session view, including F, D, the number keys and repeats.
- **Rendered badges.** Run `Scripts/capture_ui.sh --topic verify session-gallery-filmstrip session-search-stars session-gallery-totals-yes-only`. The filmstrip shows stars, a color label and a decision on the portraits. The totals show Yes only.

Tier C (handover):

- **Yes.** Run `verify.sh press f`. The toolbar reads “1 Yes” and Gallery moves to `VERIFY 02` when advancing is on. Run `verify.sh shot decisions-after-f`.
- **No and stars.** Run `verify.sh press d`, then `verify.sh press left`, then `verify.sh press 4`. Info shows four stars on `verify-02.jpg`, and its decision stays No.
- **Toggle.** Run `verify.sh press d` on the same item. It becomes Unmarked and Gallery stays on it.
- **Undo.** Run `verify.sh press z`. The No mark returns.
- **Saved.** Run `verify.sh record decisions-after`. The sidecar shows `verify-01.jpg` with `"rating": "yes"` and `verify-02.jpg` with `"rating": "no"` and `"stars": 4`.

## Gotchas

- Holding a key never repeats a decision. Press it once per item.
- Advancing after a decision depends on Settings, General, Review. Read where Gallery landed instead of assuming.
- Keys follow physical QWERTY positions by default. A run on a changed layout setting can press another action.
- Sidecar entries keep `rating`, `stars` and `colorLabel` per physical file. A RAW+JPEG pair has two entries.
