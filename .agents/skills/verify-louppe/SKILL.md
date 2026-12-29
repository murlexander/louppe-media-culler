---
name: verify-louppe
description: Use to prove a Louppe macOS app change works the way a user sees it, or when asked to run, screenshot or check the real app. Launches the installed Louppe in the background on generated disposable photos, takes window screenshots, saves the session sidecar as evidence and cleans up, all without activating apps or posting global input. Its feature map (features/) holds the recipe for each user feature. Not for Store or website images, and not a replacement for Scripts/test.sh.
---

# Verify Louppe

This skill drives the Louppe macOS app and saves proof. Run every command from the `mac/` folder of the checkout. The helper is `../.agents/skills/verify-louppe/scripts/verify.sh`; this file calls it `verify.sh`.

## Rules that apply to every run

- Alex is usually working on this Mac. Never activate an app, raise a window, move the pointer or post global keyboard or mouse events. `verify.sh` launches Louppe with `LOUPPE_BACKGROUND_LAUNCH=1`, captures windows by ID and quits through `NSRunningApplication`.
- Use only the generated media in `/private/tmp/louppe-verify/media`. Never open Alex's folders, cards, drives or Photos library.
- Drive one Louppe at a time, and only one this skill started. `verify.sh launch` refuses to start while any Louppe runs. If Alex's Louppe is open, leave it alone and report the run as blocked.
- Builds share one lock per checkout. Run `Scripts/test.sh`, `Scripts/capture_ui.sh` and `Scripts/install_local.sh` one at a time, and never while another session builds this checkout (`Scripts/doctor.sh` shows the lock). Don't edit files that a running build reads.
- Evidence goes to `~/Documents/tmp/louppe-shots/<date>-<topic>/` (default topic `verify`). Cleanup never deletes it.

## Pick the tier

| Tier | Proves | Needs |
| --- | --- | --- |
| A. Real app in the background | Launch, scanning, rendering in Gallery, the saved sidecar, relaunch state | Nothing; default |
| B. In-process events and captures | Key routing, ratings, Grid, sheets and dialogs on the production views, using `Scripts/test.sh` and `Scripts/capture_ui.sh` | A free build lock |
| C. Real app in the foreground | Key presses, menus, dialogs and file operations in the real app | Alex handing over the desktop for this task |

Louppe routes session keys only while it is the active app (`applicationIsActive` in `SessionView`), and menu commands need a focused window. So a background app can't be rated or clicked. Without a handover, prove launch and saved state with tier A, prove the interaction with tier B, and report the tier C steps as "not run". Never report them as passed.

## Launch

Tier A starts the installed app, `/Applications/Louppe.app`. To prove uncommitted code in the real app, install it first with `Scripts/install_local.sh`, the only install path. It runs the gates and its own background launch check, and stops if Louppe is running. `--app <bundle>` launches another bundle, such as a review build Alex asked for.

```sh
../.agents/skills/verify-louppe/scripts/verify.sh launch [--topic <name>] [--count 8] [--video]
```

The command generates `--count` labeled JPEGs (`verify-01.jpg`, …, every fourth one portrait), adds `verify-video.mov` with `--video` and creates an empty Export destination, `/private/tmp/louppe-verify/export`. It then starts the app with `-openFolder` and waits until our PID runs the right executable and has published the session: its own `Opening ready` log line since the launch. A `.louppe_session.json` written after the launch counts only when `log show` fails or gives no answer within 10 seconds, because the sidecar is written before the window reaches session size. A sidecar left by an earlier launch or a Welcome window doesn't count. The main window is the window-server row whose frame matches the Accessibility main window, so a helper panel or a Stage Manager thumbnail can't pass for it. Accessibility answers nothing while the screen is locked, though `screencapture -l` still works; then the largest row at least 456 × 180 points, Louppe's smallest main window, is taken. Ready prints `verify: ready: pid … (<signal>), window <id> <width> <height> <accessibility|size>`. Exit code 4 means the folder opened but Stage Manager holds the window in its strip (see Gotchas).

`verify.sh launch --reuse` relaunches on the same media after `verify.sh quit`, for persistence checks.

## Doctor

```sh
../.agents/skills/verify-louppe/scripts/verify.sh doctor
```

Run doctor first, after any failed step and whenever something looks wrong. It is read-only. It prints HEAD and dirty files, the frontmost app, whether Stage Manager is on, every Louppe PID, our instance, its windows on every layer, the selected main window and the sidecar, and the app version next to the checkout's `VERSION`. A PID that isn't "Our instance" belongs to someone else. Don't drive or quit it. `Scripts/doctor.sh` covers the toolchain, the build lock and permissions.

## Drive

- **Tier A.** Launch, then observe. `verify.sh shot <name>` captures our window with `screencapture -l` and waits until two captures match, so loading thumbnails don't end up in the proof. `verify.sh record <name>` saves the sidecar and listings of the media folder, the Export folder and `verify-*` items in the Trash.
- **Tier B.** Run the suites and capture scenarios that each feature file names, for example `Scripts/test.sh --filter HotkeyTests` or `Scripts/capture_ui.sh --topic verify session-grid-ready`. `Scripts/capture_ui.sh --list` lists the scenarios. These host the production `SessionView` offscreen and deliver real `NSEvent`s to it. Captures show the inactive window appearance.
- **Tier C (handover only).** Set `LOUPPE_FOREGROUND_UI=1` for the commands of this task. Make Louppe frontmost the way Alex agreed, then press keys with `verify.sh press <key> [--command]`, for example `verify.sh press f`. The helper refuses unless our PID is frontmost. Keys use physical QWERTY positions, Louppe's default for new setups. Click menus and dialogs through Accessibility, as [Agent environment](../../../mac/Docs/DEVELOPMENT_DETAILS.md#agent-environment) describes. Live screenshots come from `Scripts/capture_ui.sh --live --foreground` or `verify.sh shot`. Close every menu and dialog you opened before handing the desktop back.

The feature files give the exact steps per feature.

## Evidence

- Drive the path a user takes: the toolbar, keys, menus or `-openFolder`. Never call `SessionStore` setters or test hooks as proof of a user journey.
- Capture the action and the result: a shot before and after, plus `verify.sh record` for the stored result. The sidecar is the proof that a decision, stars or label was saved. File listings prove Clean Up and Export.
- Name files `<feature>-<step>`, for example `decisions-after-f.png`. Embed the PNG paths in the report. T3 can't show images from `/private/tmp`.
- Report the tier, the app version that ran (from doctor), what was skipped and why.

## Cleanup

```sh
../.agents/skills/verify-louppe/scripts/verify.sh cleanup
```

Cleanup quits only our recorded PID, waits up to 20 seconds and never force-kills. It then deletes `/private/tmp/louppe-verify` and lists the evidence folder that it kept. Run it after every run, including failed ones. If it says our instance is still running, run doctor and report the PID; don't kill Louppe by name. A tier C Clean Up leaves `verify-*` files in the Trash. Restore them with ⌘Z before cleanup, or list them in the report. Never empty the Trash.

## Gotchas

- With Stage Manager on, macOS may put the inactive Louppe window in the strip at the screen's left edge, on a fresh launch or a relaunch alike. The window-server row then shrinks to a thumbnail of about 200 × 165 points that drifts with the strip, while Accessibility keeps the full frame. Neither `screencapture -l` nor ScreenCaptureKit can capture it, and a background run can't bring it back on stage. `launch` exits with code 4 and `shot` refuses with that reason. Prove the state with `verify.sh record`, or ask for a handover to capture it. Never turn Stage Manager off yourself.
- The window opens behind the frontmost app without taking focus. Alex may see it behind his windows, or it may sit off screen. `screencapture -l` captures it either way.
- The background launch shares the official app's preferences. It keeps the folder out of Recents, but don't change Settings during a run.
- UI labels in the feature files are English and can change. If a label isn't found, search `L10n.text(` in `Sources/` for the current one. Don't edit `Localizable.strings` for a verification run.
- Launch Services hands `open` to a running instance, so `verify.sh` runs the executable directly and checks the PID's path.

## Feature map

[features/README.md](features/README.md) indexes one recipe per user feature. A proof that uses one entry point while the map lists others is incomplete: say which entry points ran.

## Keeping this skill current

- A commit that changes user-facing behavior updates the matching feature file in the same commit. Add a file for a new feature, and remove the file for a removed one.
- After changing `louppe_probe.swift`, run `verify.sh selftest`. Add a case for any window layout a run got wrong.
- Fix this skill when a run shows it is wrong: the doc, the helper or the map. A behavior that the map describes and the app no longer does is either map drift or a product regression. Report a regression; never weaken a recipe so it passes.
- A periodic maintenance pass follows poteto's `maintain-verification-skill` (cursor/plugins, `pstack/skills/maintain-verification-skill`). Read each feature against the source, drive every feature once, and land proven fixes to this directory as one local commit. The outcome is clean, changed or blocked.
