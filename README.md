# Louppe

Hey, I’m Alex, a photographer. I made Louppe to pick the good photos and videos quickly when there are too many. It’s a free, open-source app for Mac, iPhone and iPad.

![Louppe Gallery on a Mac showing a Fujifilm RAW of a tea glass on a windowsill, with stars, color label, quality cues, RAW histogram and camera settings in Info](mac/Docs/Media/2026-11-04/gallery-info.png)

![Three Louppe screens on an iPhone: Home with a connected camera, dates, trips and albums, the grid of a trip with photos marked Yes and No, and one photo in the viewer with the No and Yes buttons](ios/Docs/Media/iphone.webp)

On a Mac, open a folder and start looking, with no import to wait for. Press F
for Yes or D for No, then copy your keepers or send the rest to the Trash.
RAW+JPEG pairs, video, audio, and read-only text all fit in the same pass.
[Watch the walkthrough](https://louppe.eu/#review-demo).

On an iPhone or iPad, open a trip, an album, or a card or camera on USB-C, mark
photos Yes or No, and import only the good ones or put them in an album.

## Install

### Mac

Requires **Apple silicon and macOS 14 or newer**. Intel Macs are unsupported.

- [Mac App Store](https://apps.apple.com/app/louppe/id6820131477?pt=128797295&ct=github-readme&mt=12)
- [Direct download](https://github.com/murlexander/louppe-media-culler/releases/latest).
  Download `Louppe.zip`, unzip it, and drag `Louppe.app` into Applications.
  The download is signed and notarized by Apple; macOS may ask you to
  confirm its first launch. Updates use the built-in updater.

### Homebrew

This installs the same signed app as the direct download:

```sh
brew tap murlexander/louppe https://github.com/murlexander/louppe-media-culler
brew install --cask murlexander/louppe/louppe
```

The [Homebrew guide](mac/Docs/HOMEBREW.md) covers upgrading and uninstalling.

### iPhone and iPad

The app is in testing and is not in the App Store yet. It requires iOS or iPadOS 26.

### Windows, Linux, and Android

Not for now. I’m the only tester, and I have no other system to test on, so Louppe
runs only on Apple devices. A Linux version may come later.

## Before installing

- **Free and local.** No account, subscription, or ads. Louppe sends a few anonymous usage counts only if you choose Share. Local media works offline. On a Mac, the map view asks before it loads Apple’s map, which lets Apple see roughly where the photos were taken.
- **Your files.** Marking a photo No never deletes it. Files change only through commands you choose, and Export on a Mac copies by default.
- **Apple Photos.** Requires permission. The Mac app downloads from iCloud only if you allow it. Ratings stay local.
- **Media.** RAW, common image formats, and video. The Mac app also opens audio and text. Previews depend on the system.
- **Languages and access.** The Mac app is in English, Spanish, Simplified Chinese, Hindi, Portuguese and Arabic. The iPhone and iPad app is in English. Both support the keyboard and VoiceOver.

## The two apps

| App | Folder | Guide | How to build |
| --- | --- | --- | --- |
| Mac | [`mac/`](mac/) | [User guide](mac/Docs/USER_GUIDE.md) | Run `./build_app.sh` in `mac/`. See the [developer docs](mac/Docs/DEVELOPMENT.md). |
| iPhone and iPad | [`ios/`](ios/) | [README](ios/README.md) | Open `ios/Louppe.xcodeproj` in Xcode. |

The Mac app’s [version history](mac/CHANGELOG.md) lists every release. Two items at
the root serve installed Mac apps: `appcast.xml` is the update feed, and `Casks/`
is for Homebrew.

## Contributing

Contributions are welcome. See the [contribution guide](CONTRIBUTING.md).

## About

[MIT license](LICENSE). Place names in the iPhone and iPad app come from
[GeoNames](https://www.geonames.org) under CC BY 4.0.

I’m [Alex Markin](https://alex-markin.com). Louppe is free for everyone. If it
saves you time, you can [support my work](https://revolut.me/murlexander).
[Contact Alex](mailto:alex@louppe.eu) · [Privacy](https://louppe.eu/privacy/#app) · [Security](SECURITY.md)
