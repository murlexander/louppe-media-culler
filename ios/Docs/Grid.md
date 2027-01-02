# The grid

Trips, days, albums and cards open in one grid. When in doubt, it does what Apple’s Photos does.

- **Order.** The oldest photo is at the top and the newest at the bottom, where the grid opens. The last row is always full, and the gap is in the first one.
- **Sizes.** Pinch to change them. An upright iPhone starts at 3 in a row and goes from 1 to 8, an iPad mini starts at 5 and goes to 15. With one in a row, each photo is whole. Tiles under 84 points have no ring to mark with.
- **Title.** The line under it says how many photos there are, higher up the dates in view, and with a filter on what the filter is.
- **Clouds.** A cloud marks a photo whose original is in iCloud. The app reads the small copy on the device and downloads nothing for the grid.
- **Photos that arrive.** At the bottom, the newest stays in view. Higher up, nothing in view moves. While a finger is down, while the grid runs on, and for a moment after a mark, arrivals wait.

## Marking

A tap on the ring marks a photo Yes, and a second tap takes the mark away. A tap on the photo opens the [viewer](Viewer.md).

Hold a photo for 0.25 seconds (0.4 on the ring) and it lifts, with Delete at one end of a row and No and Yes at the other. Slide left for No or right for Yes, slide to one of the three, or let go and tap. A photo on a card has no Delete.

What a hold never does (`HoldTouch.swift`):

- Nothing is chosen within 24 points of where the finger was. 32 points to the side are enough for No or Yes, and Delete has to be reached.
- A finger that scrolls chooses nothing: not when it leaves its place within 0.15 seconds, and not when it goes 44 points past an element.
- The hold is about the photo that the tile showed as the finger came down. If the tile shows another by then, nothing happens.
- A second finger, a call, a turn or leaving the app closes it without a choice.

Undo takes back each step until the app is closed, and says so when the filter hides the photo. Clear All Marks in the filter panel is one step too. It also clears marks that the filter hides, and says how many.

## The bar and the filter

At the left of the bar are the filter button, ✓ and ✕ with their numbers. At the right is what can be done with the photos shown:

| The grid shows | The bar has |
| --- | --- |
| Only photos marked Yes (tap ✓) | Add to Album and Share |
| Only photos marked No (tap ✕) | Delete, with their number |
| A card with photos left to import | Import, with their number |

Undo is at the top right while there is something to undo. A second tap on ✓ or ✕ goes back to where you were.

The filter button opens into a menu, and offers only what the trip or card holds:

- **Marks, Photos or Videos, and file types** such as RAW, JPEG or MOV. They combine, and you can choose several types. A photo you mark stays in view until you change the filter or leave the viewer.
- **Group Similar** puts similar shots and bursts into one tile with a count.
- **Show Hidden** puts the hidden pictures among the photos.
- **RAW + JPEG as One Photo**, on a card with pairs. Otherwise each file has its own tile. Marks belong to files, so switching changes none. In Photos a pair is always one item.
- **The ways to clean up.** See “Deleting”.

Add to Album and Share take only the photos of the chosen type. An import brings every photo marked Yes, and says how many of them the filter hides.

## Hidden pictures

- iOS flags screenshots and screen recordings.
- A receipt needs a line that says “total” in one of several languages, at least three prices above it and none of them larger.
- A web picture is a PNG, GIF or WebP under 2,000 pixels with no camera and no date inside.

Everything else stays: film scans, exports, photos from messages. Receipts and web pictures leave the grid while the app reads the trip for the first time. Nothing on a card is hidden.

## Grouping

A burst is one stack. Other shots join when they show the same thing, are framed alike and were taken close together. The app adds the distance between two Vision feature prints to 1.5 times the distance between their layouts. The limit for the sum falls with the pause between the shots: 1.02 up to two seconds, 0.12 at four minutes. A longer pause always starts a new stack. A shot has to pass against the newest shot of the stack, and against the first one with a limit 1.4 times as high (`Model/Stacker.swift`).

The limits were set on 576 real shots from two cameras and checked on 505 others. An AI agent labeled the scenes before it saw any stack.

| Shots | Pairs in a stack that belong together | Pairs of one scene that share a stack |
| --- | --- | --- |
| Used for the limits | 98% | 85% |
| Kept aside | 98% | 86% |

The weak spot is a quick turn to another subject in the same place. Phone photos have hardly been tested. Vision’s prints do not work in a simulator, so stacks there say nothing about a device. `Tools/calibrate` measures the limits again.

## Deleting

Four ways lead to a deletion, and iOS asks before each one:

- **The bin in the viewer, and Delete in a hold,** are about one photo, whatever its mark.
- **Holding the bin** takes the photo off the screen and goes on. iOS asks once about all of them when the viewer closes. Until then Undo brings them back. What you don’t allow comes back marked No, and if the app is closed before, nothing is deleted.
- **Delete** in the bar takes the photos marked No that the grid shows.
- **Delete No and Unmarked** in the filter menu leaves only the photos marked Yes. Without a photo marked No it is called Delete Unmarked. It is there once a photo is marked Yes. The app asks first, with the numbers, and then iOS asks.

Rules that protect photos. Every way to delete goes through `Removal` in `Library/Deletion.swift`:

- The last two never take a photo marked Yes, and only photos that the grid shows and that match the filter now. Shots behind a cover count one by one.
- If the marks, the filter or the library change before iOS asks, nothing is deleted and the app says so.
- Asked for the cover of a burst, iOS deletes the whole burst. So a cover stays while another shot of its burst stays, and the app says why.
- Photos that iOS lets no app delete, such as synced and shared ones, are left out and counted.
- While the saved marks can’t be read, nothing can be deleted by its mark.
- In an album, the photo goes from Photos and not only from the album.
- On a card there is nothing to delete with.

Deleted photos stay in Recently Deleted for 30 days. Only Photos can bring them back, and a photo that comes back has its mark again.

## Sharing

Share opens the system’s sheet, for the photos marked Yes or for the one in the viewer. Marks stay.

- **What goes out** is the photo as Photos shows it, with its edits, in full size and in its own format. The files keep what the camera wrote into them, also the place. Of a RAW with a JPEG or HEIF, the latter goes out. A RAW alone goes out as RAW. A Live Photo goes out as a still, and slow motion at full speed.
- **From iCloud,** Photos downloads an original after the tap on Share and for those photos alone. A smaller copy never goes out in its place. The only other download is a video you play.
- **From a card,** the files are copied without an import.
- **Before the sheet,** all files are made, and the button shows the progress and cancels. If something is missing, the app says how many and why, and offers the rest.
- **After it,** the temporary files are deleted. If AirDrop has them, they stay for half an hour, because it may still be sending.

## Marks on disk

Yes, No and Unmarked are kept in one file with a second copy beside it. A damaged entry costs only itself, a damaged file is restored from the copy, and a failed save is repeated. If the file can’t be read, the app says so and adds new marks to the old ones later. Marks carry Photos’ iCloud names, so that they can find their photos on a new phone.

## Keys on iPad

Hold ⌘ for the list. The menu bar has the same commands. The letters are those of Louppe on the Mac where both apps have the command.

| Key | Grid | Viewer |
| --- | --- | --- |
| F, D | Yes, No | The same, and on to the next photo |
| Arrows | Move a photo | Left and right: a photo. Up and down: a group |
| J, L | | Previous, next |
| Return | Open | |
| Space | Open | Back to the grid |
| Page Up, Page Down, Home, End | A screen, the ends | |
| A, P, V, U, Y, N | All, Photos, Videos, Unmarked, Yes, No | |
| G | Group Similar | |
| ⌘+, ⌘− | Size of the tiles | |
| ⌘E | Add to Album, or Import on a card | |
| S, K, M | | Zoom, play, mute |
| Delete | In a hold | Ask about the photo |
| ⌘S | Share | Share |
| Z, ⌘Z | Undo | Undo |
| Escape, ⌘[ | Back | Back |

On Home, ⌘O chooses a folder.
