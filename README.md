# Louppe

Open-source media viewer and culling app for Mac.

![Louppe Gallery showing a Fujifilm RAW of a tea glass on a windowsill, with stars, color label, quality cues, RAW histogram and camera settings in Info](mac/Docs/Media/2026-11-04/gallery-info.png)

Browse photos without importing a library, choose which to keep, and copy
keepers or send rejects to Trash. Review RAW+JPEG, video, audio, and read-only
text alongside your photos. [Watch the walkthrough](https://louppe.eu/#review-demo).

## Install

Requires **Apple silicon and macOS 14 or newer**. Intel Macs are unsupported.

- [Mac App Store](https://apps.apple.com/app/louppe/id6820131477?pt=128797295&ct=github-readme&mt=12)
- [Direct download](https://github.com/murlexander/louppe-media-culler/releases/latest).
  Download `Louppe.zip`, unzip it, and drag `Louppe.app` into Applications.
  The public download is signed and notarized by Apple; macOS may ask you to
  confirm its first launch. Updates use the built-in updater.
- [Homebrew](mac/Docs/HOMEBREW.md#install) installs the same signed direct-download app.

## Before installing

- **Free and local.** No account, subscription, or ads. Six anonymous usage counts are sent only if you choose Share. Local media works offline. The map view asks before it loads Apple’s map, which lets Apple see roughly where the photos were taken.
- **Your files.** Marking No never trashes files. Export copies by default, and files change only through commands you choose.
- **Apple Photos.** Requires permission; iCloud downloads are opt-in. Ratings stay local.
- **Media.** RAW, common image formats, video, audio, and text. Previews depend on macOS.
- **Languages and access.** English, Spanish, Simplified Chinese, Hindi, Portuguese, Arabic; keyboard and VoiceOver support.

## Documentation

- [User guide](mac/Docs/USER_GUIDE.md): usage, Apple Photos, file handling, and shortcuts.
- [Developer docs](mac/Docs/DEVELOPMENT.md): setup, architecture, tests, and releases.
- [Version history](mac/CHANGELOG.md)
- [Contact Alex](mailto:a@alex-markin.com) · [Privacy](https://louppe.eu/privacy/#app) · [Security](SECURITY.md)

In the app, open **Help → Louppe Help** for a quick reference and your current
keyboard shortcuts.

## Contributing

Contributions are welcome. See the [contribution guide](mac/Docs/DEVELOPMENT.md#contributing).

## About

[MIT license](LICENSE); created by [Alex Markin](https://alex-markin.com);
you can [support Louppe](https://revolut.me/murlexander).
