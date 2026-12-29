# Development and release

[Documentation](README.md) · [User guide](USER_GUIDE.md)

## Contributing

[Open backlog](../BACKLOG.md) · [Build/test rules](../AGENTS.md) · [Version history](../CHANGELOG.md)

Fork this repository, work on a branch in your fork, and open a pull request
against `main`. This app repository is self-contained: source, tests, fixtures,
build tools, and engineering instructions are included. The parent workspace,
website, marketing assets, and private signing credentials are not needed for
normal development. Read [AGENTS.md](../AGENTS.md) before changing code.

Use full Xcode with the current macOS SDK. From the `mac/` folder of your clone:

```sh
Scripts/doctor.sh                  # toolchain, checkout and desktop state (read-only)
Scripts/test.sh --filter <regex>   # or --gates, --full; add --foreground only with the desktop
Scripts/install_local.sh           # gates, build, verified install, background launch check
Scripts/capture_ui.sh --list       # offscreen screenshots of named UI states
```

The scripts source `Scripts/lib/xcode_env.sh`, which sets `DEVELOPER_DIR` and
`SDKROOT` to full Xcode and puts build products in
`/private/tmp/louppe-build-<checkout>` (`LOUPPE_SCRATCH_PATH`; release builds use
`LOUPPE_RELEASE_SCRATCH_PATH`). Plain SwiftPM works too:
`swift test --disable-keychain --scratch-path /private/tmp/louppe-build`. Keep
`--scratch-path` when the checkout is in iCloud Documents or another File
Provider folder, because the default backend ad-hoc signs debug and test
bundles. Every script uses SwiftPM's default backend; Xcode 27 deprecates
`--build-system native`.

CI skips the build and tests when a change touches nothing the Mac app needs:
documentation (except `CHANGELOG.md` and `Docs/UPDATES.md`, which the build and
tests read), `ios/`, `Casks/` or `appcast.xml`
([classifier](../../.github/scripts/classify_changes.sh)). The credential scan
always runs, and the check still reports success. A push that skips the build
doesn't re-test earlier code, so a red code run stays red on its own commit.

Tests that activate the app or make windows key skip unless
`LOUPPE_FOREGROUND_UI=1` (`test.sh --foreground`; CI sets it). A few older tests
still order windows onscreen without taking focus. The app writes `.louppe_session.json` into
an opened folder within a few seconds; launch checks use disposable media,
`-openFolder`, and `LOUPPE_BACKGROUND_LAUNCH=1` (no activation, no Recents entry).

Sparkle is a public, checksum-pinned dependency; the XMP parser sources are vendored.
The guides below cover affected checks and local app packaging. Optional hardware,
RAW-corpus, and release acceptance checks document their separate requirements.

| Guide | Use |
| --- | --- |
| [Development details](DEVELOPMENT_DETAILS.md) | Ownership, file safety, persistence, media, and native UI |
| [Performance](PERFORMANCE.md) | Resource policies and subsystem limits |
| [Speed tests](SPEED_TESTS.md) | Repeatable measurements and comparisons |
| [Review builds](REVIEW_BUILD.md) | Isolated local builds and launch checks |
| [Automatic updates](UPDATES.md) | Direct-download feed and signing |
| [App Store](APP_STORE.md) | Sandboxed packaging and submission |
| [Homebrew](HOMEBREW.md) | Cask maintenance |
| [XMPCore integration](XMP_TOOLKIT_INTEGRATION.md) | Parser pins, boundaries, and tests |

[1.12 release preparation](Archive/2026-10-21/RELEASE_1.12_PREPARATION_2026-10-21.md) records
the review, verification, acceptance limits, and handoff for that release.
The [1.11 record](Archive/2026-10-15/RELEASE_1.11_PREPARATION_2026-10-15.md) retains its Store submission history.

## Local review build

Only when the owner asks for an isolated review copy, run
`DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer ./Scripts/build_review.sh`
to create `dist/louppe - to review.app` and its ZIP. Its identity, preferences,
and window state are separate from `Louppe.app`; automatic updates are off.
`VERSION` still supplies its version. Ratings use the compatible
`.louppe_session.json`, so experiment with copies of media. See
[review builds](REVIEW_BUILD.md).

## Utilities

`build_app.sh` builds/packages the app. `Scripts/` contains release verification,
review packaging, signing/notarization, Store packaging, update-feed preparation,
Homebrew maintenance, and credential/localization checks. Shared resource/service
helpers are used by packaging.

`Tests/run_performance_checks.sh`, `run_scrollbar_checks.sh`, `run_video_checks.sh`,
and `run_resource_bundle_checks.sh` cover native/filesystem contracts. The last
two performance checks make a real Trash/restore round trip on disposable files;
in a restricted sandbox, rerun them with permission to use the Trash
(`LOUPPE_SKIP_REAL_TRASH=1` skips them, as CI does).
`Tests/run_file_volume_remount_check.py` uses disposable volume images.
Speed runners and comparisons are described in the speed-test guide above.

## Historical records

[Archive](Archive/) holds dated implementation/release records, audits
and benchmark reports by date. Completed outcomes remain in
those records and version history; the backlog contains open work and later ideas.
Scratch paths in them describe the original runs. The raw logs, JSON and images
some reports name are in git history only: `git show c380b1d7:<path>`.
