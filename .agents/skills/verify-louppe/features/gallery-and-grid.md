# Gallery and Grid

A user reviews items one at a time in Gallery, with the Browser strip and the Info panel, or compares many items in Grid. G or the toolbar's Gallery and Grid control switches views. Arrows, J and L move between items.

## Sub-features

- `view-gallery` shows the current item large, with Browser and Info.
- `view-stand-in` shows a blurred picture in the photo's exact place until the sharp one arrives: the thumbnail, or for a JPEG XL photo without one the small preview in its header. That one also shows while an arrow key is held; thumbnails and sharp photos wait for a rest of 40 ms.
- `view-photos-item` shows an Apple Photos item like a file: zooming loads the full file in place, Play loads a video, and an item in iCloud without the permission gets one line with **Download from iCloud**. Tiles show an iCloud symbol.
- `view-grid` shows thumbnails with decision, star and label badges.
- `view-switch` switches views with G, the toolbar control or View, Gallery or Grid.
- `view-navigate` moves with arrows and J and L. Up and down move by row in Grid.
- `view-panels` shows or hides Browser with Q, Folders with T and Info with W.
- `view-photos-info` shows in an Apple Photos review only what Photos knows without a download: file name, date, size in pixels, type and place. Filter and Sort leave out what needs the files.
- `view-scroll` scrolls Browser and Grid vertically only.
- `view-player-menus` changes a video’s speed and subtitles from the two buttons beside the volume in the player bar; each takes the accent color when it is not 1× or Off.

## How to get to it (user POV)

- The toolbar control whose segments are named `Gallery` and `Grid`.
- Keys G, Tab (unless macOS Keyboard Navigation is on), Q, T and W.
- The View menu and the Command Palette.

## Driving it with verify.sh

Preconditions:

- A fresh launch with `--video`.

Tier A:

- **Gallery.** Run `verify.sh shot view-gallery`. Gallery shows `VERIFY 01`, the Browser strip on the leading side and Info on the trailing side.

Tier B:

- **Grid and scrolling.** Run `Scripts/test.sh --gates`, which includes `BrowserScrollTests`, `GridScrollTests` and `PersistentVerticalScrollerTests`. All pass.
- **Rendered views.** Run `Scripts/capture_ui.sh --topic verify --pair session-gallery-ready session-grid-ready`. The pair shows the same session in both views, light and dark.
- **Apple Photos review.** Run `Scripts/capture_ui.sh --topic verify 'session-photos-info*' popover-filter-photos popover-sort-photos`. No row or section says that something is unavailable.
- **JPEG XL stand-in.** Run `Scripts/test.sh --filter JPEGXLHeaderPreviewTests`. It mounts Gallery offscreen and checks place, shape, colors and replacement. The launch fixtures hold no JPEG XL photos.
- **Apple Photos items.** Run `Scripts/capture_ui.sh --topic verify 'session-photos-item-*'` and `Scripts/test.sh --filter PhotosLazyReviewTests`. The captures use painted photos and a made-up library; never open a real one.

Tier C (handover):

- **Switch.** Run `verify.sh press g`, then `verify.sh shot view-grid`. Grid shows nine tiles and the toolbar's `Grid` segment is selected.
- **Navigate.** Run `verify.sh press right` twice, then `verify.sh press g`. Gallery shows `VERIFY 03`.

## Gotchas

- A JPEG XL photo without a thumbnail shows nothing until it is decoded when its header has no preview, or when size, orientation, bars or colors leave doubt. That is intended.
- Tab moves focus instead of switching views when macOS Keyboard Navigation is on. Use G.
- Offscreen captures show the inactive window look, with grey traffic lights and muted selection.
- Layout changes need RTL captures too. Add the `-rtl` scenarios.
