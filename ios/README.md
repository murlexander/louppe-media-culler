# Louppe Pocket

An iPhone and iPad prototype for one job: turning 500 trip photos into a post. It works on the real Photos library, has no dependencies and never uses the network. It adds picks to albums. It never edits or deletes a photo.

1. **Open a trip.** The app finds trips from dates and places on the device. Albums and any date range work too.
2. **Scan the grid.** Near-identical shots sit in one stack with a count. Screenshots, receipts and saved pictures are hidden, and the menu at the top right says how many and can show them. Pinch to change the tile size.
3. **Choose in one touch.** Hold a stack to see it large, slide sideways through its shots, slide up for Yes or down for No, then lift. A tap on the ring in a tile's corner marks it Yes without opening it.
4. **Compare when it is close.** Tap a stack. Drag across the photo to flip between shots in place, or put two side by side at the same zoom. “Only This” keeps one, marks the rest No and returns to the same spot in the grid.
5. **Shape the post.** Picks line up in the tray. Drag to reorder them, then add them to a new or existing album in that order. The count turns red past the 20 photos a carousel holds.

Ten picks from 512 photos into a new album take 19 touches: one to open the trip, 5 scrolls, 10 holds and 3 for the album. Apple Photos takes 61 for ten picks made from thumbnails alone: 40 scrolls, 10 taps and 11 to select, name and save. Opening its bursts to compare shots adds more. `TouchTests` counts both.

Keys on iPad: arrows move, F is Yes, D is No, Space opens and closes, Z undoes. In the viewer, S shows two shots and Return is “Only This”.

## Run it

You need Xcode 27 and an iOS 26 or later simulator. There is no signing.

```sh
open Pocket.xcodeproj                  # choose a simulator, press Run
Tools/seed.sh <pictures folder> <udid> # optional: 648 test pictures, 512 of them one trip
```

`Tools/make-project.py` rewrites the project file. `Tools/calibrate` measures stacking against the test library's known scenes. Tests: `xcodebuild test -scheme Pocket -destination id=<udid>`.

## How it decides

- **Trips.** Home is the place with photos on the most different days within four months. A run of days more than 60 km from it is a trip. Names come from a list of 65,000 towns inside the app, because Apple's geocoder needs the network.
- **Stacks.** Shots within four minutes whose Vision feature prints are close to both the last and the first shot of the stack.
- **Camera photos.** iOS flags screenshots. A receipt is a photo with four or more lines ending in a price. A saved picture is a file that names no camera.
- **Decisions.** Yes, No and Unmarked, as in Louppe, kept in one file on the device.

## What a real product still needs

- **A run on a phone with a real library.** Vision's feature prints return random values in the simulator, so the simulator uses a plain substitute. The limit for devices was measured on a Mac with synthetic bursts. Real bursts, snow and faces will need their own tuning.
- **A way to correct a stack**, by splitting it or taking a shot out.
- **iCloud originals.** The app shows the local copy and says so. Louppe on the Mac asks before it downloads, and this should too.
- **Video and Live Photos.** Only stills are shown.
- **Sharing to Instagram.** The app stops at the album.
- **Sync with Louppe on the Mac**, translations, and a credit for GeoNames in the app.

Place names: [GeoNames](https://www.geonames.org), CC BY 4.0.
