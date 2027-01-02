# Development

[Rules](../AGENTS.md) · [Architecture](ARCHITECTURE.md) ·
[Contributing](../../CONTRIBUTING.md) · [Backlog](../../BACKLOG.md) · [Version
history](../CHANGELOG.md)

## Build and test

Run these from `mac/`, with full Xcode and the current macOS SDK installed:

```sh
Scripts/doctor.sh                  # toolchain, checkout and desktop state (read-only)
Scripts/test.sh --filter <regex>   # or --gates, --full; add --foreground only with the desktop
Scripts/install_local.sh           # gates, build, verified install, background launch check
Scripts/capture_ui.sh --list       # names of the screenshots it can take
```

Plain SwiftPM works too:
`swift test --disable-keychain --scratch-path /private/tmp/louppe-build`. Keep
`--scratch-path` if the checkout is in iCloud Documents or another File Provider
folder.

Guides: [speed and feel tests](SPEED_TESTS.md), [updates and releases](UPDATES.md), [App
Store](APP_STORE.md), [Homebrew](HOMEBREW.md), [XMP parser](XMP_TOOLKIT_INTEGRATION.md).

## Toolchain

- Use full Xcode with its own SDK. The Command Line Tools lack XCTest and the SwiftUI
  macros, and an inherited `SDKROOT` breaks the build even when `DEVELOPER_DIR` is
  right. `Scripts/lib/xcode_env.sh` sets both. Never get around an error with an older
  SDK, which leaves out the current look.
- Build products must stay outside iCloud. File Provider adds Finder metadata to
  bundles, and then signing or `codesign --verify` fails. The scripts use
  `/private/tmp/louppe-build-<checkout>` (`LOUPPE_SCRATCH_PATH`); release builds use
  `LOUPPE_RELEASE_SCRATCH_PATH`. Verify and install from a copy outside iCloud. Put
  fixtures in `/private/tmp` too, or they can come out hidden.
- `swift test -c release` doesn't compile, because tests use debug hooks. Measure
  optimized code with the runners in [speed tests](SPEED_TESTS.md).
- Scripts run in zsh without an agent's helpers. Quote globs, and use `grep` and
  `find`, since `rg` may be missing.

## Launching

- The app writes `.louppe_session.json` into an opened folder within seconds. Use
  disposable media with `-openFolder` and `LOUPPE_BACKGROUND_LAUNCH=1`, which neither
  activates the app nor adds to Recents.
- `open` hands over to a copy that already runs and drops the new environment. Check
  the process's path before trusting a launch.
- The official identity shares the person's preferences, recents and folder access.
- Accessibility and Screen Recording are separate permissions. Ask `doctor.sh` once per
  session and don't trust an older note.
- While the screen is locked, window queries return only the application, and clicks
  miss. Check the lock before suspecting code.
- Posted events reset the system's idle timer, so idle time doesn't show whether the
  owner is back.
- Driving the live app takes the desktop. Do it only after the owner handed it over,
  with Louppe in front and owning the point you click. Use the toolbar's view buttons,
  not Tab. Close every menu and sheet you opened.

## Screenshots

- `Scripts/capture_ui.sh` draws a hidden window, so the window looks inactive, and
  popovers, sheets and glass are plain. It is for layout only, never for Store, website
  or README pictures.
- `--live --foreground` raises real windows and needs the desktop. It restores the app
  that was in front.
- `--accent <RRGGBB>` tries a custom accent without saving it, `--language ar` shows
  Arabic.
- A window just above the desktop, behind every app, still draws real glass for
  ScreenCaptureKit.
- A session toolbar appears only in an `NSHostingController` with
  `sceneBridgingOptions = [.toolbars, .title]`.

## CI

- `.github/workflows/quality.yml` skips the build when a change touches only
  documentation, `ios/` or `Casks/`
  ([rules](../../.github/scripts/classify_changes.sh)). `CHANGELOG.md` and
  `Docs/UPDATES.md` count as code, because the build and tests read them. The
  credential scan always runs.
- Two jobs run side by side: the debug build with all tests, and the release build with
  its verifiers. Warnings in the app fail the debug build, warnings in
  tests don't.
- A skipped push doesn't test earlier code again, so a red run stays red on its own
  commit.
- CI sets `LOUPPE_FOREGROUND_UI=1`. Elsewhere, tests that raise windows are skipped,
  and a skipped test hasn't passed.

## Old reports

`git ls-tree -r --name-only 6eb18985 Docs/Archive` lists them from `mac/`, and
`git show 6eb18985:mac/Docs/Archive/<path>` prints one. The raw logs and pictures some
of them name are in `c380b1d7`. The pages before this layout are at `81f32bce`, for
example `git show 81f32bce:mac/Docs/PERFORMANCE.md`.
