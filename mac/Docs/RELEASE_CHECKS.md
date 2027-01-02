# Checks by hand before a release

Tests and pictures can't show these. Run what the release touches, and count nothing as
passed until it ran in the place named here. What was never checked and matters most is
in the [backlog](../../BACKLOG.md#needs-alex-or-hardware). The other steps are in
[Updates](UPDATES.md#release).

Use copies of media, never originals. Only Alex runs a check that deletes from Apple
Photos or a camera.

## Photos and ratings are safe

- **Pulling a card or drive.** Unplug during Copy, Move and Organize. Close the lid or cut
  the power during a job. Reconnect a pinned archive on an SD card and on exFAT
  (AUD-03, 06, 10, 14, 15, 18).
- **exFAT card.** Rename, Organize, Undo and recovery after an interruption, with accented
  names too.
- **Slow and network drives.** Export's check before copying, and Stop during Copy, on a
  slow destination. Info reading Exif from a removable or network drive. Recovery that
  reads whole files there.
- **Folders in iCloud, such as Desktop.** Open a folder made seconds earlier, mark while it
  uploads, then Clean Up without a rescan.
- **Marks from a parent or subfolder.** In the signed Store build, a subfolder opened alone
  brings in nothing from its parent. With a pin or recent on the parent it does, also after
  the parent was renamed. In the direct build, this raises no privacy question with a real
  pin. Session files in subfolders on exFAT and other removable drives.
- **Dragging out.** A drop in Finder on the same volume copies, with no key, ⌘ or ⌥, and
  leaves the source unchanged. The Trash in the Dock refuses it. Dragging from an inactive
  window leaves Louppe behind the target, and a plain click activates it.
- **Switching folders quickly** through Finder, the Dock and pins, in the signed Store
  build.

## Cameras

- **Any camera on a cable.** macOS's question appears on a normal launch. Open the camera, mark, export, and stop Clean Up halfway.
  `LOUPPE_REAL_CAMERA=1 Scripts/test.sh --filter CameraFolderTests` only reads.
- **Each new brand.** Whether a RAW stays when its JPEG is deleted. Louppe keeps a copy
  until the camera has shown it (`CameraFolder.partners`).

## Apple Photos, with a real library

- **Deleting.** Declining changes nothing. Shared and synced items, a burst cover and a shot
  picked from a burst are left out. An item that someone else added to a Shared Library
  follows what `canPerform(.delete)` says.
- **Photos that are only in iCloud.** Pinch to zoom, take Download from iCloud back while a
  video loads, work offline, use the System Settings buttons in Permissions, and hear
  VoiceOver on the iCloud button.
- **Adding to albums.** Several batches, canceling, taking access away, and the app ending
  in the middle. Only with Alex's yes to changes in the library.
- **Portrait and rotated videos.** Full bars at the top and bottom while playing and while
  resizing.
- **Store build.** Old batches of its temporary files are removed, and tried again after a
  failure, inside the sandbox.

## The signed Store build

- The map loads inside the sandbox after Show Map.
- A camera opens, exports and cleans up. Try one that has to send whole files too.
- Each of the six usage counts arrives once, from the direct build as well. Don’t Share
  sends nothing.
- Copy from a subfolder of an external drive to which Louppe has access. Drag out, Open
  With after a saved folder was opened again, and the share menu.
- Finder's Open With and Services on several photos on the Desktop, a drop on the Dock icon,
  and the question about the folder.
- Access that is out of date or was taken away, and a card that comes back (AUD-03).
- Show in Finder from Export's result, after the sheet gave up its access.
- Tips, as [App Store](APP_STORE.md#optional-tips) describes.

## VoiceOver and keyboard

- Photos while a folder opens and after: names, reading order and actions, also after
  scrolling. Marking, toggles in tiles, Open With and Open in Maps.
- Toolbar: Yes and No totals, “Review tips”, and the status as two lines read once, with no
  announcements while the count changes. Folder rows read one count, the path reads as one
  value, and so does the disabled “All Media › folder” row.
- Map: order of the pins, a group's label, marking, and the notice about items without a
  location.
- Start screen and Settings: the question about usage counts (heading, question with its
  link, Share, Don’t Share), its switch, and Alex's letter (heading, text, buttons). Return
  presses no button in the letter.
- Filter and Sort: headings, and focus while warnings stack up.
- Player bar: names of the speed and subtitle buttons.
- Info: the inspector, the histogram's buttons, and “on” or “off” after P and X.
- Jobs: VoiceOver lands on Stop Copying… and says each step once. Results are said once as
  the sheet closes. Export's list of destinations, its Preset menu, the XMP retry, and Undo
  after a Rename or Organize that failed in part.
- Scroll bar in Grid: the month is read without an announcement for each move.
- Full Keyboard Access: Tab and Space to the ✕ of a job, both clear commands, and the
  shortcut map in Settings through the chosen key, **Assign…** and back to the key after
  Clear. The map's keys are 27 points high (arrows 12), below the 36-point touch size, and
  take one Tab each.
- ISO and JIS keyboards, dead keys and input methods, and own shortcuts in a real shoot.
- Increase Contrast and Differentiate Without Color: selection outlines while switching
  windows, over bright and dark media.

## Screen, pointer and touch

- **Gallery.** Pan a RAW at 100% away and back: tiles are sharp, and nothing says
  unavailable by mistake. Focus peaking with P on real RAW photos at Fit and 100%: noisy
  shadows, dark portraits, soft and sharp frames, its outline over bright, dark and purple
  photos, with the clipping overlay, and its icon in Info. The limits were set on test
  charts, JPEG previews and three NEFs.
- **Map, light and dark.** Pinch, scroll, double-click, the zoom buttons, quick clicks on
  neighboring pins, Shift-drag, and groups coming apart. Press F in a steady rhythm for half
  a minute with “advance after decision” on: every photo glides in, and every pin stays on
  its spot. The light map's veil lies under the town names and has no seam at the date line.
  With Wi-Fi off the notice appears, and it goes when the map loads again.
- **Video.** Full screen, Picture in Picture, and the sound coming back when the volume
  slider moves on a muted video.
- **Displays.** Moving between a Retina and another display, resizing and full screen while
  photos load (AUD-28). Softness of previews from an SD card.
- **Glass panels.** Progress and results of Copy, Move, Metadata (XMP), Rename, Organize,
  Clean Up, Photos Open and Add to Album over bright and dark photos, with Reduce
  Transparency and Increase Contrast. Grid's Play button over a white frame with the same
  settings. The window takes no clicks in Info and the toolbar while a job runs. Escape
  cancels the checks of folders and destinations.
- **Results.** They close after 6 seconds, and wait while the pointer is on them. Rename and
  Organize start counting after the refresh, and ⌘Z and Undo work during it and after. The
  sheet shrinks from setup to progress to a result with problems. “Reading Photos
  selection…” shows in the chooser.
- **Pointer and trackpad.** Diagonal scrolling and momentum, the month beside the scroll
  bar with a mouse and a trackpad, and both kinds of scroll bars. Shift and ⌘ clicks while a
  folder finishes opening. Dragging Info's width, also with Reduce Motion. Dragging rows in
  Rename and pins on the start screen to the edge. A drop on the Dock icon while Louppe
  starts and with a folder open. The choices inside Sort and Filter.
  Even motion on a real display (AUD-28).
- **Touch, on a touch display or an iPad with Sidecar.** Scrolling Grid and Browser with one
  finger, a tap in Browser, a pinch in Gallery.
- **Browser.** Its frames with real thumbnails, cues and badges on portraits, panoramas and
  video.
- **Accent color.** Choose a swatch and a color from the color panel, start Louppe again,
  then return to purple. Look at what macOS draws in its own purple: the focus ring of
  Filter's search, selected text, menu highlights, and the default button of an alert.
  Repeat it with Increase Contrast. VoiceOver names the swatches and the chosen one.

## Other apps, files and drives

- Lightroom Classic, Capture One and Photoshop take the files of Open With. Preview and
  Default App open them. Open in Maps shows the right place.
- Share a real pair as JPEG Only and as RAW + JPEG, with an AirDrop that arrives. Export's
  sheet closes after it.
- A drive that sleeps, is ejected and comes back while the start screen shows.
- A pinned archive on a real exFAT drive opens on the folder last used, in light and dark.

## Older macOS

- **macOS 14:** the first map and its muted look, popovers of the toolbar, the Range, Year
  and Date choice, buttons in sheets, selected thumbnails in an inactive window, held keys,
  the alert of Clear Stars and Labels, the month beside the scroll bar, and accessibility
  settings. Open in Maps on 14.0 to 14.3 and on 14.4 or newer.
- **macOS 14, 15 and 26:** sheets that change size, and panels without glass.
- **RAW 9:** older or unsupported Macs, missing parts, failed downloads and compressed
  Fujifilm RAFs (AUD-03).

## Languages

- **Arabic:** Filter with “Show scroll bars: Always”, the Review tips popover, toolbar
  totals in a narrow window, job panels, and the dual and plural forms in Clean Up. Filter's
  Decision row still runs left to right.
- A native reader for new text in Spanish, Portuguese, Simplified Chinese, Hindi and Arabic.
  The letters that stand for color labels are م ص خ ز ب in Arabic and ल प ह न ब in Hindi.
