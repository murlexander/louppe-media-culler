# Louppe 1.15.0 (20) release — 8 December 2026

Alex approved the rollout once the remaining tests passed (“run the rest of tests, if all good, use the roll out procedure”). Release tag `v1.15.0` is `c16dd659`: the 2 December glass progress panel work and its 8 December cleanup, plus the release fixes below.

## Release fixes

- `2502852a`: the standalone performance and media checks stopped compiling after `SessionStore` took over the Export flow. Plain types moved out of view files, the performance check compiles the Export flow files with XMP stubs, and `IsolatedDefaultValues` matches the package's Swift 6 mode.
- `8a07be31`, `dfafd89b`: CI failed timing assertions on `93a56c73`, twice with the same Export test. `ProgressLockTests` ignores reads a loaded runner made after the mount deadline, and `ExportPanelHandoffTests` presses Escape until the panel's ✕ takes it back after "Stop copying?" closes.
- `c16dd659`: CI failed the camera label-grouping ratio twice on `dfafd89b` (×2.42, ×2.79, limit ×2.3) after ×1.68 on 30 November with the same image and toolchain. The 30 November and current trees measured ×1.85 and ×1.86 here on efficiency cores, so the check now compares the median of three alternating pairs, as the search check does; the limit is unchanged.

## Verification

- Offscreen `--full` (2,013 tests) on the integrated source: 2 failures, `GridScrollerDateLabelTests` (track click) and `OriginalFileDragTests` (drag start event), while Alex used the Mac; both passed 4 of 4 alone. The same source passed `--full` earlier the same day.
- Window-raising suites with the Mac idle over 300 s, 45 tests: 42 passed, 2 skipped by design (`CaptureScenariosTests` needs `capture_ui.sh`; `ConnectedDrivesTests`' hosted accessibility test). `PopoverSurfaceTests` hit the known `InvalidTransition` after `ConnectedDrivesTests` and passed alone.
- Install gates 59/59 on `da290e3c` and again on the published tip. Performance checks 77/77; media and scrollbar checks pass; the strict CI build passes.
- [Quality 48120606761](https://github.com/murlexander/louppe-media-culler/actions/runs/48120606761) passed on `c16dd659`: 2,013 tests with 0 failures, performance 74/77 with the 3 real-Trash checks skipped (camera grouping ×1.76).
- `verify-louppe`: a source pass over all six feature files fixed four drifts (`da290e3c`). The live pass wasn't run because Alex's Louppe was open; the backlog lists it with the missing Apple Photos feature file.

## Direct download

- Built from `c16dd659` with `Scripts/lib/xcode_env.sh` and `LOUPPE_SCRATCH_PATH=$LOUPPE_RELEASE_SCRATCH_PATH`. Notarization accepted (request `3c7c7600-6702-45b7-b69a-01983f14177f`) and stapled; `verify_release.sh --publishing` and `--app-store` passed.
- ZIP: 9,734,488 bytes, SHA-256 `ba2d58c286f59616be198388d9d09267b8150e1c4489805642e8d585ca319b93`. [GitHub v1.15.0](https://github.com/murlexander/louppe-media-culler/releases/tag/v1.15.0) is public and Latest; the public, latest-download and signed ZIPs are byte-identical.
- Signed feed commit `f859176a`; the updater URL serves identical bytes; `sign_update --verify` accepts the feed and the ZIP signatures.
- The Homebrew workflow committed `5b4146fe` (cask 1.15.0, exact ZIP hash) without a push race.
- All six louppe.eu language pages serve the latest-download link, which resolves to v1.15.0; none hard-codes a version.

## Installed app and update

`/Applications/Louppe.app` holds the released archive since 8 December (Louppe was not running). Its 198 `Contents/` entries match the release with symlinks compared as links; signatures, Gatekeeper (Notarized Developer ID) and stapling pass.

The retained 1.14.1 driver was gone, so a new headless driver (`headless-update.swift`, `run-idle-checks.sh`) was linked to the public 1.14.1 archive's Sparkle 2.10.1 and signed with the Developer ID identity (team P6F95J4ZPA), outside iCloud. At idle 314 s it updated an isolated public 1.14.1 (19) copy (SHA-256 `d4766fe6…e157`, matching the 1.14.1 record) to 1.15.0 (20) from the public feed: all 9,734,488 bytes downloaded and installed without launching the app. The updated `Contents/` matches the release; strict signatures, Gatekeeper and stapling pass. Alex's Louppe preferences are identical before and after.

## App Store

Package built from a detached checkout of `c16dd659`: `store/Louppe.pkg`, 8,632,843 bytes, SHA-256 `8e58ddb871b4b6cf81b216bc5284be5d4fe9d823a7d2eb9e70a4353095c04230`. Alex delivered it in Transporter on 8 December.

Version `034909e7-1fdc-440a-81de-1365d78cbb88` (1.15.0, build 20, encryption "No") carries What's New for all 11 locales, inherited metadata and automatic release. Submission `cf45de5f-863c-4050-8395-c6e886db433f` was submitted at 19:58 UTC on 8 December; Apple approved it and the App Store released 1.15.0 at 22:48 UTC the same day.

The 1.14.1 review ZIP could not be downloaded from App Store Connect and was no longer on this Mac. A replacement `store/sample-media.zip` (33,274,293 bytes, SHA-256 `870b3bb1cbd01d4d259191879a42af780e0bce1dfc8051b0cf938f640458701d`) holds `Louppe sample media/XT508469.JPG` and `XT508522.JPG` from `media-library/2026-09-26/demo-media/September shoot/`. The review notes now name that folder and those two files and say the set has no video, audio or text files.

Featuring nomination `a2f79fda-73fd-4908-b315-8cc1177ae130` (App Enhancements, SUBMITTED, publish date 8 December, all countries and the 11 store locales) describes the 1.15 update.

Artifacts, the rebuilt update driver and logs are retained in ignored `dist/release-preparation/1.15.0-20-2026-12-08/`. The 1.14.1 folder with the previous driver was no longer on this Mac.
