# Louppe verification map

This folder is the maintained source for verifying Louppe's user-facing behavior. Read this index, then use the matching feature file as the recipe. [SKILL.md](../SKILL.md) holds the rules, tiers and helper.

## Baseline preconditions

- Run commands from the `mac/` folder of the checkout. `verify.sh` means `../.agents/skills/verify-louppe/scripts/verify.sh`.
- `verify.sh doctor` reports no Louppe that this skill didn't start.
- `verify.sh launch` has printed `verify: ready`. The media folder holds `verify-01.jpg` to `verify-08.jpg`, plus `verify-video.mov` with `--video`. Every item starts Unmarked, with no stars and no color label.
- Tier B needs a free build lock. Tier C needs Alex's desktop handover for this task and `LOUPPE_FOREGROUND_UI=1`.

## Driving conventions

- Start each recipe from a fresh launch unless it says otherwise.
- Prefer keys and accessibility names (the toolbar's `Gallery`, `Grid`, `Clean Up`, `Export`) over coordinates.
- Treat commands as literal.
- Restore what a recipe changed (⌘Z or Clear) before the next recipe, or launch fresh after cleanup.

## Proof and skip reporting

- Proof pairs a screenshot of the action's result with the stored result: a sidecar field, a file listing or a test result.
- Record the feature ID, tier and entry point with each artifact.
- Report an entry point that couldn't run with the command you tried and the missing precondition. Don't count it as verified through another entry point.

## Feature entry contract

Each feature file starts with an H1 title and one paragraph on the behavior a user sees. Then come exactly four H2 sections, in this order.

1. `Sub-features` lists short IDs, one line each.
2. `How to get to it (user POV)` lists every user entry point.
3. `Driving it with verify.sh` starts with `Preconditions:` and pairs each action with an exact command and the observable result, grouped by tier.
4. `Gotchas` lists traps that waste or invalidate a run.

Keep implementation details out. Name user paths, stable names, required state, commands and proof.

## Features

- [Open a folder](./open-folder.md) covers launch, scanning, the first Gallery view and the saved session.
- [Decisions, stars and labels](./decisions-and-ratings.md) covers F and D, 0 to 5 stars, color labels, undo and the saved sidecar.
- [Gallery and Grid](./gallery-and-grid.md) covers switching views, Browser, Info and navigation.
- [Map](./map.md) covers the first opening, groups, the area filter and items without a location.
- [Clean Up](./clean-up.md) covers Trash No, its confirmation and Undo.
- [Export](./export.md) covers copying or moving Keepers (Yes) to a folder and writing Metadata (XMP).
- [Rename and Organize](./rename-and-organize.md) covers renaming, organizing, their result panel and Undo.
- [Settings](./settings.md) covers the General, Keyboard shortcuts and Permissions pages and the accent color.
- [Usage counts and support asks](./usage-counts-and-support.md) covers the start screen's sharing choice, its Settings switch, Alex's support letter and one ask per launch.
