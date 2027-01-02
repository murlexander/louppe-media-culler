# Louppe for iPhone and iPad

Hey, Alex here. I made this app to choose the good photos and videos of a trip quickly, right on the phone. It works on your Photos library, and on cards and cameras you plug in.

It never edits a photo, deletes only what you tell it to, and never changes anything on a card. It has no dependencies.

## What it does

1. **Open a trip, some days or an album.** The app finds trips from dates and places, on the device. A camera or card stands at the top of Home while it is connected.
2. **Look through the grid.** It works like the grid of Apple’s Photos. Screenshots, receipts and small web pictures are hidden, and one tap shows them.
3. **Mark.** Tap the ring on a photo for Yes, or hold the photo and slide left for No or right for Yes.
4. **Look closer.** Tap a photo. The next one comes in the same place at the same zoom, so that two similar photos can be compared.
5. **Use the result.** Add the photos marked Yes to an album, share them or import them from the card. Delete those marked No.

Undo takes back every mark. How each part works, and the rules it keeps:

| Page | What it covers |
| --- | --- |
| [Home](Docs/Home.md) | Trips, dates, the calendar, albums, the start of the app, tips and the anonymous counts |
| [Grid](Docs/Grid.md) | Order, sizes, holding a photo, filters, grouping, deleting, sharing, keys |
| [Viewer](Docs/Viewer.md) | Swiping, the wheel under the photo, marking, zoom, reading ahead |
| [Cards](Docs/Cards.md) | Cards, drives and cameras, importing, Guess Location, what each camera needs |

## What uses the network

- Tips, through Apple.
- The original of a photo you share or a video you play, when it is only in iCloud. Photos downloads it.
- Apple’s map of your trips.
- Five anonymous counts, only after you chose Share. [Home](Docs/Home.md#anonymous-counts) says what is in them.

## Requirements

- iOS or iPadOS 26 or newer.
- Xcode 27.1 or newer to build it. A simulator needs no team or account.

## Run it

Open `Louppe.xcodeproj`, choose a simulator and press Run.

On your own iPhone or iPad:

1. Connect it by cable and tap Trust. Turn on Developer Mode in Settings, Privacy & Security.
2. In Xcode, choose your team under Signing & Capabilities of the Louppe target. If the bundle identifier is taken, add a word to its end.
3. Choose the device and press Run. An app signed with a free account stops opening after 7 days.

`Tools/make-project.py` writes the project file. Folders are synchronized, so a new file needs no change there.

## Test it

```sh
Tools/seed.sh <pictures folder> <udid>                                 # fills a booted simulator with test photos
swiftc -O -swift-version 5 Tools/make-card.swift -o local.nosync/make-card
local.nosync/make-card <pictures folder> <card folder>                 # makes a folder that looks like a camera’s card
Tools/test.sh <udid> <card folder>                                     # builds and runs the tests
Tools/test.sh <udid> <card folder> -only-testing:LouppeUITests/FlowTests
```

An iPad runs only the tests in `Tools/pad-tests.txt`. The script fails when a test fails, when nothing ran, and when a test was skipped that `Tools/test-skips.txt` does not name. `NOBUILD=1` runs the last build again, and `SHOTS=<folder>` takes pictures of the screens. On a new simulator the two purchase tests fail the first time.

`DeleteFlowTests` deletes photos. Run it only on a simulator.

Simulators have no USB port, no iCloud originals and no Vision feature prints. These variables set up a start for a test, in the Debug and Testing configurations only:

| Variable | What it does |
| --- | --- |
| `POCKET_STORE` | Name of a separate file for marks. It also turns off the letter, the counts and what Home remembers |
| `POCKET_CARD` | A folder that counts as a connected card while it exists |
| `POCKET_CARD_SLOW_COPY` | Holds each copy from that card back by so many milliseconds |
| `POCKET_CHOOSE` | The folder that Choose Folder opens |
| `POCKET_GROUP`, `POCKET_SEPARATE` | `1` or `0` for Group Similar, and for RAW and JPEG as two photos. `keep` leaves them as they were |
| `POCKET_FEW` | How many trips and albums Home shows |
| `POCKET_LETTER`, `POCKET_TIPS` | `first` or `again` shows Alex’s letter. `all` or `none` sets what is for sale |
| `POCKET_COUNTS` | Shows the question about anonymous counts |

## Where things are

| Folder | What is in it |
| --- | --- |
| `Louppe/Views` | Home, grid and viewer. `Views/Flow` is the thumb in the viewer |
| `Louppe/Library`, `Louppe/Model` | Photos, trips, deleting, marks, filters, grouping |
| `Louppe/Cards`, `Louppe/Sharing`, `Louppe/Support` | Cards and import, sharing, tips and counts |
| `LouppeTests`, `LouppeUITests`, `Tools` | Tests and the scripts for them |
| `Store` | App Store text, pictures and release steps |

Place names: [GeoNames](https://www.geonames.org), CC BY 4.0.
