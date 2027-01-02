# Louppe 1.16.0 (21) release, 2 January 2027

Alex tried the signed build in `/Applications` and approved it the same morning (“1.16 is approved, submit”). Tag `v1.16.0` is `e93fa6b1`.

## Checks

- Full suite on the release sources: 1,495 tests, 51 skipped, 0 failures. Gates passed: localization, video, scrollbar, resource bundle, signature, credential scan, performance 71/71.
- [Quality 53276398374](https://github.com/murlexander/louppe-media-culler/actions/runs/53276398374) passed on `81374921`. It differs from the tag only in `ios/`.
- Speed on an M2 Pro with 17,000 photos, nine samples: Yes or No in Gallery 14 to 34 ms, filter on 14.5 to 32 ms, filter off 8 to 26.5 ms.
- Not checked: a real card or camera, exFAT and network volumes for accented names, VoiceOver, macOS 14, and sound returning when the volume slider moves on a muted video (read in the code only). `verify-louppe` wasn't run on the final build, because Alex's Louppe was open.

## Direct download

- Notarization accepted (request `6e193437-64ed-42ec-b9b5-f9a3129a2e92`) and stapled; `verify_release.sh --publishing` passed.
- Update from 1.15.0: an isolated copy found 1.16.0 in the public feed, updated itself through Sparkle and matched the release file for file.
- `Louppe.zip` and `Louppe-update.zip`: 10,789,829 bytes, SHA-256 `75dd78808c40b1de1745e31a4205de63a0d488fe4626700cf1db2ba9cf217bed`. The public files and the latest-download link give the same hash.
- [GitHub release](https://github.com/murlexander/louppe-media-culler/releases/tag/v1.16.0). Feed commit `c379147e`; the public feed is byte-identical. Homebrew cask commit `75c2d231` names the same hash.
- The website's 1.16 pages went live right after it, in six languages.
- `/Applications/Louppe.app` is this notarized build, installed at 10:00 before the release; its launch check passed.

## App Store

Built from a detached checkout of the tag: `store/Louppe.pkg`, 9,682,985 bytes, SHA-256 `91be79fd693f2e914c7157b5c5111007ed21683a636a2ca6f7773b239a44c0a4`. Alex delivered it in Transporter. Texts for 15 locales come from `mac/Docs/app-store-1.16/`; the release is manual. Submission `5cca40fd-61df-4550-9435-5405c95b992a` is waiting for review since 10:51.
