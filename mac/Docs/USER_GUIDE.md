# Louppe user guide

[Install Louppe](../../README.md#install) · [Documentation](README.md)

Use **Help → Louppe Help** for a quick reference and searchable shortcuts
that reflect your saved keys. This guide covers the full workflow in the
current source; installed releases may differ. Check the
[version history](../CHANGELOG.md) for changes.

- [Quick start](#quick-start)
- [Apple Photos](#apple-photos)
- [Review and file handling](#review-and-file-handling)
- [Map](#map)
- [Media and inspection](#media-and-inspection)
- [Keyboard shortcuts](#keyboard-shortcuts)
- [Interface languages](#interface-languages)

## Quick start

1. Open a folder or memory card.
2. Review media in Gallery or Grid; switch from the toolbar or the View menu.
3. Press **F** for Yes or **D** for No.
4. Filter, sort, select, clean up, organize, or export.

In Finder, select a media folder and choose **Services → Open in Louppe**.
Install Louppe in Applications first to register the service. It opens the
folder in the existing window.

To review only some files, select them in Finder or on the Desktop, then
Control-click and choose **Open With → Louppe** or **Services → Open in
Louppe**, or drop them on Louppe. They must be in one folder. The toolbar says
**Selected in** and the folder's name, and Clean Up and Export see only those
files. Decisions are saved in that folder, so they are there when you open all of
it later, and the other files' decisions stay as they were.
Rescan keeps the selection. Opening more files replaces it instead of adding to it. Rename,
Organize and Pin need the whole folder: choose **File → Open Whole Folder**. Text files open by
dropping them in the Louppe window or through Open With → Other. The App Store version may ask for
access to the folder, once each time you start Louppe. If you choose another folder there, it asks again.

You can also drop one folder onto the Dock icon or anywhere in the main window,
including while reviewing another folder. Louppe saves current decisions before
switching and keeps your chosen review-window size.

On Welcome, choose **Pin Folder…** to keep a folder shortcut without opening it.
Pinned folders remember the current photo and browsing position. Disconnected
folders stay visible; their menu offers Locate and Unpin. While Welcome is open,
Louppe reads a pinned folder in the background when its drive connects, so it opens faster.
Previously opened pins can show cached photos immediately, with the toolbar's
loading indicator while Louppe checks the folder. Photos added or removed since
the last visit appear correctly when checking finishes; decisions and file
actions become available then. Pinning does not copy your originals.

Recent folders on a disconnected drive are hidden and come back when it connects.

Large folders open in the normal review window as soon as their files are
listed, on the subfolder you were last in and where you left off. While Louppe
checks the rest, you can move with the arrow keys, switch between Gallery and
Grid, and show Info. In a subfolder, T shows or hides Folders, and the Browser
returns when checking finishes. Marking, sorting, filters and file commands
start when it finishes. A wide enough window counts the checked photos. Esc clears
the selection, then cancels.

A folder, photo, video or audio file made on another computer can have a name macOS
can't read. Louppe opens the rest of the card, and a notice names what it left out.
Those photos and files aren't shown or changed, so don't erase the card yet. Rename
them on the computer that made them, then rescan (⌘R). Point at the notice to see
more of the names. If an older session has decisions for files that weren't found,
they may be in a folder that was left out, so Louppe keeps them and asks you to
rename it before you review.

![Louppe Grid of Greek landscape RAWs grouped by date, with decisions, stars and color labels on each photo and the first photo selected in purple](Media/2026-11-04/grid-overview.png)

*Grid for comparing and selecting frames.*

When Grid is sorted by date, dragging the scroll bar's knob shows the month and year
of the photos you're passing, or “Unknown date” for items without a capture date.

The toolbar shows the item position, Yes and No totals (No appears once
something is marked No) and save status. Unmarked is a normal state, not
unfinished work. Clicking the status shows review tips while they are enabled. The floating photo control has Fit and zoom from 30% to 400%.
Double-click anywhere on the zoom control to Fit.
Pinch to zoom; pan with two-finger scrolling or dragging.
**S** returns custom zoom to centered 100%, then toggles Fit; **A** toggles
Phone size. **Help → Louppe Help** has searchable shortcuts. Restore dismissed
tips with **Settings → General → Show quick-start tips while reviewing**.

Yes/No, stars, and color labels are independent. **No never trashes files.**
Pressing **Mark Yes** (**F**) or **Mark No** (**D**) on an item already marked
that way makes it Unmarked and stays on that item. With several items
selected, they become Unmarked only when all have that decision; otherwise all
are marked (a Mixed RAW+JPEG pair is marked). A new mark moves to the item after
the marked ones and stops at the last one; holding a key never repeats it. Ratings save automatically; reopen the folder
to continue.

Export starts with **All selected** when you select items, otherwise with
filtered **Keepers (Yes)**. **4–5 stars** includes either decision. Check the
matching count before choosing a destination. Export copies by default;
Move transfers originals and cannot be undone; Metadata (XMP) writes ratings
to sidecars for other apps. When a Copy or Move finishes without problems,
the sheet closes and a short notice with **Show in Finder** (**Show First
Folder** for routed copies) appears over your photos for a few seconds;
results with problems stay in the sheet.
**Clean Up** sends files to macOS Trash.
**Organize Source Folder** builds folders from decisions, dates, ratings,
and other metadata.

## Archive folders

When the opened folder has subfolders, two buttons at the top of the leading
pane switch it between **Browser** and **Folders** in one click. In Grid, the
sidebar toolbar button opens Folders; choosing Browser there returns to
Gallery. Info stays on the right. Folders with no subfolders keep the original
Browser/Grid layout without folder controls. Louppe remembers whether you last
used Browser or Folders.

Select a folder to browse it without rescanning or opening another session.
After a click, the keyboard controls the media again, so arrows keep moving
through items. With keyboard navigation turned on, Tab moves focus into the tree, where
arrows move between folders. The button at the pane's top right expands or
collapses every folder (Option-click a disclosure triangle for one branch).
Collapse All keeps the current folder visible and never changes the folder
you are reviewing. Drag the pane's edge to fit long names; double-click the
edge to restore the standard width.

Counts include subfolders and count a RAW+JPEG pair once when pairing is
enabled. Empty folders remain visible but
dimmed. **All Media** shows the entire archive. When the tree is hidden or
showing Browser, a breadcrumb inside a subfolder lets you return to an
ancestor. It stays hidden at All Media and while the folder tree is visible.
A folder's context menu or breadcrumb menu can turn off **Include Subfolders**
for direct items only; the context menu also offers **Show in Finder**.
Metadata filters apply inside the chosen folder. Folder counts describe the
inventory before those filters, so a nonempty folder can have no filter matches.

Louppe remembers each folder's current item and independent Browser/Grid position,
plus the expanded folders. Missing or replaced directories fall back to a verified
ancestor. Originals, decisions and the archive's single save location stay intact.
Opening a folder also includes decisions saved by earlier sessions of its
subfolders, and of a parent folder you pinned or opened recently; for each
file the most recent decision, stars and color win. Only the opened folder's
session file is written.
If saved browsing positions cannot be read, **Reset Folder Navigation** starts
fresh browsing memory and preserves the old memory files beside it. Decisions
and originals are unaffected.

Export, Clean Up, Rename, Organize, Clear All Decisions and Clear Stars and
Labels follow the current folder scope. Their All choice reads **Current Folder**, or **Entire Archive**
at All Media. Filtered and Selected narrow it further. Paired RAW+JPEG files stay
together even when a partner is outside the chosen folder; check the preview and
confirmation before file work. Yes/No totals and Clear availability follow
the folder before metadata filters. Navigate to All Media explicitly for archive-wide work.

## Apple Photos

Choose **File → Open Apple Photos…** and allow access to Photos. Select your
library or an album, and with **Dates** all dates, the last week, the last 7 days or
dates you choose. **Open** shows everything that matches in Gallery or Grid.
The chooser remembers the source, dates and order, and reads the library again each time.

**Download from iCloud** decides what happens with photos and videos that aren't on
this Mac. With it on, they download when you view, play or copy them. With it off,
Louppe downloads nothing from iCloud and shows what is already on this Mac. The
switch is on when you first choose photos. Turn it off there or in **Settings → Permissions**.

Opening a selection doesn't download it. Pictures load as you browse. Zoom in and
Louppe loads the full-size file by itself, as for a RAW file in a folder. Play loads
the full-size video. Loading shows progress and stops when you move on. Even for a
small picture, Photos may download the whole photo from iCloud. Louppe can't limit this.

**Copy** saves one full-size file at a time and checks the space for each. The total
size isn't known in advance. Louppe keeps up to 5 GB of full-size files at once and
removes each one when it is no longer needed, or when you switch or close the review.

Choose a different Photos selection from **Filter → Choose Photos…**.
Yes/No, stars, and colors save locally by Photos asset ID across overlapping
selections. **File → Add to Album…** adds current, selected, filtered, or all
reviewed items to an existing album, or a new album inside a Photos folder.
Confirm the exact scope and destination first. Existing memberships and originals
stay intact; local ratings do not change Favorites. Cancel stops remaining
additions; completed additions stay. Album additions have no Louppe Undo.

**Clean Up** deletes from Photos: the selection, the items marked No, or No and
Unmarked, for All, Filtered or Selected. Louppe asks first, even for **⌘⌫**, and
then macOS asks once more. Deleted items go to **Recently Deleted** in Photos,
where you can recover them for about 30 days. Only the person who added an item to
an iCloud Shared Library can recover it. With iCloud Photos, deleted items leave all
your devices, and they always leave the whole library, not only the album. If you
recover an item, its marks return with it. **⌘Z** can’t bring it back.
Louppe leaves out and counts items that Photos can’t delete, such as shared or
synced ones. It also leaves out shots of a burst unless you include every shot,
because Photos could delete the rest with them. With access to only some photos,
every burst shot stays.

Info shows each item’s file name, date, size in pixels, type and place without
downloading it. Filter and Sort leave out what needs the files. To find exact
duplicates or similar photos, copy your picks to a folder and open it. Export copies
full-size files to one folder. Rename, Move, Organize, XMP and RAW-only or JPEG-only
Trash don't work on Apple Photos items.

This uses the System Photo Library. Louppe shows and copies photos without the
edits made in Photos.
Clipping (X) and focus peaking (P) work on the picture you see, without another download.
Live Photos use their still image. A RAW+JPEG pair in Photos is one item and uses
its main file. Hidden items are excluded. Libraries on unmounted drives and
unavailable files must be made accessible in Photos first.

## Review and file handling

- Dates are the clock time the camera or phone wrote in the file, wherever your
  Mac is, so a RAW and its JPEG agree. Info shows the time zone if macOS reads one.
- Filter and sort by decisions, stars, colors, dates, folders, camera details,
  file types, and media properties. **Filter → Date taken** narrows by range,
  year, or individual dates; each choice is kept when you switch between them.
- To see one kind of file, press **⌘K** and type “videos only”, “raw only” or
  “jpeg only”. The palette lists the kinds and types in the open folder. Each
  choice replaces the last and other filters stay on; **Show All Types** brings
  the rest back. A grouped RAW+JPEG pair counts as its own type, RAW + JPEG.
- Fuji film simulation appears in Info and **Filter → Film simulation**. Include
  any combination of the recorded simulations, including monochrome and ACROS
  variants; hidden photos keep their decisions. **All** restores that facet.
- Info shows a video's camera, lens and exposure like a photo's, and its picture
  profile, color, bit rate and sound, when the camera wrote them in the file.
  Exposure can change while recording; Info shows the start of the recording.
  Filter, Sort, Rename and Organize use a video's camera details too.
- **Map** (**M**) shows the items where they were taken. See [Map](#map).
- **Sort → Folder hierarchy** shows root files, then each folder before its
  descendants. Reversing changes sibling order; headers show relative paths.
- **Sort → Review groups → Analyze Folder Locally** finds exact duplicates,
  likely similar photos, and bursts. Analysis stays on your Mac and never
  changes ratings or files automatically. **View → Review Groups** offers the
  same groups; **Return to Normal Review** exits them.
- **Filter** can group matching RAW+JPEG files as one item while retaining
  separate decisions, stars, and colors. Without a same-named JPEG, a RAW pairs
  with its HEIC/HEIF, then JPEG XL file in the same folder.
- **Edit → Clear All Decisions…** (**R**) makes the folder's items Unmarked
  and keeps stars and labels. **Edit → Clear Stars and Labels…** removes stars
  and color labels and keeps decisions. Both ask first above 15 items and undo
  in one step with **⌘Z**.
- **Clean Up** offers **Trash No…** and **Trash No + Unmarked…**; the
  confirmation counts No and Unmarked items separately, and Mixed RAW+JPEG
  decisions stay. It supports All Media, Filtered, and Selected scopes, plus
  RAW-only or JPEG-only Trash for unambiguous RAW+JPEG pairs. **⌘Z** restores the batch
  before closing the session, while files remain in Trash. **⌘⌫** trashes the
  selection without a dialog; marking **No** never trashes anything. In an
  [Apple Photos](#apple-photos) review, Clean Up deletes to Recently Deleted instead.
- **Organize Source Folder** previews nested folders before moving files.
  **Rename Files…** supports single names and metadata-based batches. Drag
  filename parts into order; dates follow the Mac’s preferred format with safe
  filename separators. Extensions stay unchanged and recognized RAW+JPEG/XMP
  families follow. When renaming or organizing finishes without problems, the
  sheet closes and a notice over your photos shows the count with **Undo**
  for a few seconds. **⌘Z** restores renamed files and organized locations during
  the open session. Without **Sequence**, files that would share a name get a
  number per shared name, oldest first (`2026.02.20_001`), skipping names
  already in the folder. Name collisions never overwrite another file.
- Export Copy and Move support All Media, Filtered, and Selected scopes.
  **Route copies to multiple folders** previews decision, stars, color,
  file-type, or media-type rules before copying.
- Drag photos, videos or other files from Grid, Browser or a Gallery photo at
  Fit or Phone size into Finder or another app to **copy** their originals;
  RAW+JPEG pairs bring both files. Dragging a selected item drags the whole
  selection; dragging any other item drags only that one. Louppe offers only
  Copy: Finder copies even on the same drive, and the Trash refuses the drop.
  In Grid, drag the photo itself; dragging from empty space or a filename still
  selects a range. A zoomed Gallery photo pans instead. Missing originals, and
  files replaced since Louppe scanned them, are left out (Open With too). Apple Photos items can't be dragged; use Export → Copy.
- **File → Share…** (also in the Grid, Browser and Gallery context menus and the
  Command Palette) sends the selected originals with AirDrop, Messages, Mail or
  another app from the macOS share menu. In **Export**, **Share…** sends the items
  Copy would include, without XMP sidecars, and the sheet closes once they are
  sent. It stays open if originals were missing and names how many. When a
  RAW+JPEG pair is included, choose **JPEG Only…** or **RAW + JPEG…**. Not available for
  Apple Photos items or photos still on a camera.
- **File → Open With** (also in the Grid, Browser and Gallery context menus and
  the Command Palette) opens the same originals in place in Lightroom Classic,
  Capture One, Photoshop or Preview, whichever are installed, or in each file's
  **Default App**. Louppe only hands the files over; what the app does next,
  such as importing them into a catalog, is up to that app. Opening more than
  50 files at once asks first; a RAW+JPEG pair counts as two files.

**Settings → General** holds review defaults, RAW display, the accent color,
quality cues, getting-started tips, updates, and optional support.
**Appearance → Accent color** changes the color of selection, switches and
main buttons at once: click a swatch, or the color well for any other color.
The first swatch returns to Louppe purple.
Louppe adjusts the color's brightness so it stays readable in light and dark,
so a bright yellow turns mustard on a light background. Greys, black and white
take a slight purple, so selection still stands out. Yes and No stay green and red.

Until you answer, a small panel at the bottom of the start screen asks whether
to share six anonymous counts with Louppe: that you chose **Share**, your first
Yes or No, a Yes or No on a later day within 30 days, your first finished job,
such as Copy or Clean Up, and your first use of a camera or card and of Apple
Photos. Each is sent once,
with only the week and whether Louppe came from the App Store or as a download
(“existing” instead of the week if you used Louppe before 1.16);
never your photos, file names, folders or Mac. **What’s sent** opens the privacy page with the full list. **Don’t Share**
sends nothing, and Louppe works the same either way.
**Settings → Permissions → Share anonymous stats** changes the choice at any time;
turning it on later sends what already happened.

If you sort photos regularly, a short letter from Alex opens on the start screen, at most every six
weeks, and once after you update to 1.16. From the second letter on, **Don’t Ask Again** ends them.

**Settings → Permissions** shows what Louppe may use, and each can be taken back
there: access to Apple Photos, **Download from iCloud**, Apple's map and the
anonymous counts. Buttons open the matching pages of System Settings.

**Settings → Keyboard shortcuts** holds key assignments. Review and
New folders set defaults for advancement,
Gallery/Grid, sort, and dividers in new folders. Rescan keeps the current
layout. Connected drives and cards appear on the start screen with capacity
and a folder chooser.

A camera on a USB cable appears there too, even one that never shows up as a
drive. One that does show up as a drive works like a card. Click any other, and
its photos and videos open like a folder. They stay on the camera: Louppe reads
what it shows and forgets it when you close the folder. Rate, filter, sort,
compare and use the map as usual. Your ratings are saved on the
Mac, because most cameras accept no files by cable, and are there again when you
reconnect the same camera. Use **Rescan Folder** to see photos taken since.

- **Export → Copy** puts your picks into a folder you choose.
- **Clean Up** works if the camera lets a computer delete photos. Each photo is
  copied to this Mac's Trash first, then deleted from the camera. Undo can't put it
  back on the camera. You can delete only the JPEG or only the RAW of a pair. The
  first time, Louppe checks that the camera kept the other file. If it didn't, a copy
  is in the Trash and Clean Up stops.
  Photos that are protected in the camera stay, and Louppe goes on with the rest.
- Move, Rename, Organize, Metadata (XMP), Share, Open With, Show in Finder and Exact
  Duplicates are grayed out: they need files on the Mac. Copy your picks first.
- If the cable comes loose, photos that already loaded stay visible. Connect the
  camera again and Louppe goes on.

Photos on an iPhone or iPad open from Apple Photos.

**Slow connection** beside a camera or drive means that it supports USB 3 but
runs at USB 2 speed. A USB 3 or USB-C 10 Gbps cable, or another port, makes its
photos load faster. Louppe shows nothing when it can't tell.

The first time, macOS asks whether Louppe may use files on a removable volume;
that includes cameras. If you didn't allow it, turn it on in **System Settings →
Privacy & Security → Files & Folders → Louppe → Removable Volumes**.

Louppe has no list of supported cameras: it reads every camera that offers its
photos over USB, whatever the brand. If yours doesn't appear or shows no photos,
switch it on, set USB in its menu as below, and connect it again. Names differ a
little between models. Webcam, streaming, remote shooting and charging modes
hide the photos.

| Camera | USB setting in the camera's menu |
| --- | --- |
| Canon EOS R | **Photo Import/Remote Control** (older models need no setting) |
| Fujifilm | **USB Card Reader** |
| GoPro | **MTP**, not GoPro Connect |
| Hasselblad | **Mass Storage** in the message on the camera |
| Leica | **PTP** or **Mass Storage**, not Apple MFi |
| Nikon Z | **MTP/PTP** |
| OM System, Olympus | **Storage** or **MTP** |
| Panasonic Lumix | **PC(Storage)** |
| Pentax | **MTP** |
| Ricoh GR | no setting |
| Sigma | **Mass Storage** |
| Sony Alpha | **Mass Storage (MSC)** or **MTP**, not Remote Shooting |

A camera in a storage mode appears as a drive, with everything a drive can do. On a Sony, MTP gives only the card in slot 1, so prefer Mass Storage.
Many cameras can't send a clip over 4 GB by cable. Louppe names the ones it can't
show; use a card reader for them. If the camera can't be opened, quit other apps
that use it, such as EOS Utility or Image Capture.

Ratings save to `.louppe_session.json` in the opened folder. An identity-bound
local backup can protect the session when that folder or card is unavailable.
Ratings come back by themselves when you copy the folder, when a file returns,
and when another app writes a location or caption into a photo and keeps its
modification date. If a file's contents and date both changed, as after a new
export, its stars and color label stay and Yes or No is cleared, because Clean Up
deletes by it. A new photo that reuses an old name on a card starts without marks.
Sessions saved by 1.11 use a newer format that 1.10 cannot read.

## Map

Choose **Map** in the toolbar or press **M** to see photos and videos where they
were taken. M again returns to Gallery or Grid. Filters, sort, selection, decisions
and undo are the same in all three views.

- **Groups.** Photos whose thumbnails would touch form a group with a count.
  Zoom in and it comes apart. Click a group to select all its photos. Double-click
  it to zoom to them. **Shift**-click or **⌘**-click adds another pin to the selection, and only
  that pin.
- **What is left.** A bar on a group shows its decisions: a whole green line for Yes, a dashed
  red one for No, and an empty part for photos you have not marked. A group without
  decisions has no bar.
- **What a key reaches.** F, D, stars, labels and ⌘⌫ act on what you selected, or
  else on the current photo while its pin is in view. If you have moved the map away from
  the current photo, the first press only brings it back. Press again to mark it.
- **A pin's menu.** Mark Yes, Mark No and Clear Decision act on that pin. If the pin is part
  of your selection, they act on the whole selection, and the menu says how many items that is.
- **One photo.** Click a photo to make it current. Double-click it, or press
  Return, to open it in Gallery. From then on F, D and ⌘⌫ act on that photo alone, even if
  its whole group was selected. The map keeps its position for when you return.
- **Keys.** The arrows, J and L step through the photos on the map in their usual order, and
  ⌘A selects all of them. Items without a location are left out. The map moves
  only when the next photo is out of view. ⌘+ and ⌘− zoom. **Share…** and **Open With** in the
  File menu reach the same photos as a mark.
- **One place.** **Show Only This Area** hides everything outside the map's edges.
  To choose a smaller area, hold **Shift** and drag a rectangle. Gallery and Grid
  show the same area. **Show All Places** or Filter's Reset clears it.
- **No location.** The count at the bottom of the map opens the items that saved
  no location in Grid. **Filter → Location** has the same choice.
- **RAW and JPEG together.** The location comes from the RAW file. Louppe leaves the
  JPEG closed to open the folder faster, so it uses the JPEG's location only if you
  have reviewed that folder with RAW and JPEG separate before. The count's help tag says how
  many pairs this affects.

The map comes from Apple, and **Apple can see roughly where your photos were taken**,
because the map opens on those places. As you move and zoom, Apple sees which area is on
screen, as in Apple Maps. Louppe sends Apple no photos or file names. Nothing loads until you
choose **Show Map**, which Louppe asks once on each Mac. To take that back, turn off
**Settings → Permissions → Show Apple’s map**. An open map disappears at once. Without a
connection the map is empty, and the photos keep their places on it.

Locations come from the files themselves. Louppe reads them with the date and
camera, and never writes one. In a folder you opened with an earlier version,
they appear shortly after opening. If Louppe can't finish reading them, for example because the
drive was disconnected, the map says so and offers **Rescan Folder**.

## Media and inspection

Zoom with the slider or pinch; pan with two-finger scrolling or dragging.
Double-click a point in a photo to inspect it at 100%. Use the photo size
controls to return to Fit, 100%, or Phone size.

Louppe supports common camera RAW, JPEG, TIFF, PNG, HEIC, HIF (Fujifilm, Canon,
Sony), JPEG XL (.jxl), WebP, AVIF, video, audio, and text formats. Unsupported files remain available to rate and export.
Opening a folder skips hidden items, packages such as Photos libraries, Capture
One's own `CaptureOne` cache folders (those holding only `Cache` and `Settings`
folders) and Lightroom `.lrdata` preview folders. Capture One session folders
such as Capture, Selects and Output are scanned normally.
Gallery has Fit, Phone size, true 100% zoom, playback, metadata, histogram,
clipping information, and optional quality cues. VoiceOver and keyboard review
are supported.

The bar under a video or sound has two small buttons beside the volume. The first
shows the playback speed: 1×, 1.5×, 2× or 2.5×. The second holds the subtitles. Current
macOS also supplies native caption-style options. If a file has several audio tracks,
choose one in the same menu; **Automatic** follows system preferences, including
described audio when provided by the file. Grid has no bar: change the speed there with
its keys or in the Command Palette (⌘K).
Manual choices stay with the current item when switching Gallery/Grid. Audio levels
and the waveform cover the file's default track only.

For RAW photos, **Fast** uses previews below 100% and Apple RAW rendering at
100% and above. **Settings → General → RAW display** can use RAW at all zoom levels.
The Gallery zoom bar stays focused on Fit and magnification; **Use Preview**
remains an explicit fallback after a RAW loading failure.
Apple rendering may differ from your editor or the camera JPEG.

RAW display settings offer **Apple Default** or opt-in **RAW 9**.
RAW 9 requires macOS 27, a supported file, and Apple’s model resources; it
uses more time and memory. Failure offers Retry or **Use Apple Default**;
Louppe never silently switches decoders. Grid and Browser retain fast previews.

For RAW files, the histogram switches from **Preview** to **RAW** after a scaled
linear analysis, independent of photo rendering. Other photo formats have no
source tag. The **X** overlay measures the displayed rendering.

**Focus peaking** (**P**, **View → Focus Peaking**, or the focus icon in Info's
Histogram header) outlines crisp, in-focus edges in light purple, with a dark
rim on mid and light tones, so you can see where focus landed without zooming. The icon stays purple
while peaking is on, like the clipping icon beside it. It
measures the displayed photo, works at Fit and 100%, and draws over the clipping
overlay when both are on. Edges count as sharp by their width, not their
contrast: a soft photo shows few or no outlines, and smooth areas and grain stay
clear. Fit measures the downsized preview, which looks sharper than 100%; check
critical focus at 100%.

**Filter → Quality cues** finds High ISO, Slow shutter, Near-white and Near-black
areas. Set their switches and thresholds in **Settings → General → Quality Cues**; cues
appear inside Browser/Grid tiles and above the Info histogram. Info gives their
values, and so does resting the pointer on a tile's icons; clicking them selects
the photo. Checks prioritize
photos you view and pace the remaining folder in the background. Use **Pause checks**
and **Resume checks** in Filter; Pause stays in effect until you resume. Cues never
set decisions.
**Filter → Capture bursts** groups consecutive photo times within the chosen gap;
set the interval in **Settings → General → Capture bursts**. It can merge separate shutter
presses or cameras. Inferred dates are labeled.

When a photo has valid GPS coordinates, **Info** shows them with an **Open in
Maps** button (not for a fix the camera marked void, or 0,0). Louppe sends that point nowhere until you click the button; Maps then
shows it. To see all photos at once, use [Map](#map).

Text previews are read-only and selectable. TXT, TEXT, MD/MARKDOWN, XML,
JSON, CSV, TSV, LOG, YAML, and YML appear alongside media. Markdown supports
headings, lists, bold, italic, and web/email links; other formats show source
text. UTF-8 and BOM-marked UTF-16/32 are supported up to 1 MiB per file.
Enlarge document text to 200% with **Settings → General → Accessibility → Text preview size**.

## Keyboard shortcuts

Shortcuts work while reviewing media. Text fields, dialogs, and native macOS
controls keep their normal shortcuts.

In **Settings → Keyboard shortcuts**, choose **Follow keyboard layout** or
**Physical key positions**. Physical positions keep the same finger movements
when switching layouts, including Dvorak; position names refer to QWERTY keys.
New setups start with physical positions; saved choices are retained.
Choose a key on the keyboard map to see its actions, or search the grouped editor.
Choosing a key only filters the editor. If the key is free, **Assign…** adds it
to an action you pick, with that action's usual view and media context. Pointing
at a shortcut in the editor lights its key on the map. Use **Add shortcut** to
record another key, click an existing binding to replace it, or use its remove button.
Letters, numbers, punctuation, arrows, Tab and Space can be assigned. Each
matching mode keeps its own bindings.

Click Command or Shift on the keyboard to preview modified shortcuts; holding
the keys previews them temporarily, and choosing a key while holding them keeps
that layer on. Command shortcuts follow the current Mac
keyboard layout independently of physical review positions. Export, Command
Palette, Rescan and Enclosing Folder accept several Command or Shift-Command
letter or arrow shortcuts.
Their aliases appear with the corresponding actions in the same editor.
Standard Mac and modified navigation shortcuts remain read-only.

**When** limits a key to a view or media type. A key can serve different actions
only when their contexts do not overlap: Left Arrow navigates outside Gallery
video and seeks within a playable Gallery video. Conflicts name the existing
action and overlapping context. Reset an action with its reset button, or use
**Restore shortcut defaults** to reset the current review mode and Command
shortcuts together. Menus, the Command Palette, Help and tooltips reflect the
saved keys and contexts. Escape retains its native selection/cancel behavior.

Use View or the Command Palette to choose Browser or Folders, show or hide the
sidebar, and expand or collapse folders. Previous/Next Folder skips empty and
container-only folders; Next from All Media goes to the first folder with direct
media. Next Folder with Unmarked Items goes to the next folder whose own items
(not its subfolders') include an Unmarked item or a Mixed pair.
Entering a folder keeps the current item when it belongs there; otherwise it
starts at the first Unmarked (or Mixed) item. Enclosing Folder returns to the parent,
including container-only folders.
Show Current Item’s Folder keeps that item current. Go to All Media restores the
whole archive. The palette also lists folder paths for archives of up to 2,000 folders.
Folder commands require an archive hierarchy. They wait during file operations;
Q and T remain available to switch sidebar content.

The table below lists the defaults. **Help → Louppe Help** shows your current
assignments and their view/media contexts, including customized keys.

| Shortcut | Action |
|---|---|
| **F** | Mark Yes; advance if enabled in Review settings. Press again to make it Unmarked |
| **D** | Mark No; advance if enabled in Review settings. Press again to make it Unmarked |
| **0** to **5** | Clear the star rating or assign 1 to 5 stars |
| **← / →** | Previous / next item; in Gallery video, seek 0.5 seconds |
| **↑ / ↓** | Previous / next item in Gallery and Map; previous / next row in Grid |
| **J / L** | Previous / next item |
| **Space / K** | Play or pause video/audio; Space advances on photos |
| **Shift + ← / →** | Seek 5 seconds in Gallery video |
| **S** | Toggle true 100% zoom in Gallery |
| **A** | Toggle phone-sized preview in Gallery |
| **X** | Show or hide the clipping overlay in Gallery |
| **P** | Show or hide focus peaking in Gallery |
| **Tab / G** | Switch between Gallery and Grid; from Map, open Grid |
| **M** | Show the map; again to return to the previous view |
| **Q** | Show or hide the Gallery thumbnail browser; switch from Folders to Browser |
| **T** | Show or hide Folders in Gallery or Grid |
| **[ / ]** | Previous / next folder with direct media, in outline order |
| **⌘↑** | Enclosing folder; top-level folders return to All Media |
| **W** | Show or hide the Info panel |
| **⌘+ / ⌘−** | Make Grid thumbnails larger / smaller; zoom the map |
| **E / ⌘E** | Open Export |
| **R** | Clear All Decisions in the current folder (asks first above 15) |
| **Z / ⌘Z** | Undo the latest review or file action |
| **⌘O** | Open another folder |
| **⌘R** | Rescan the current folder |
| **⌘F** | Open Filter and focus Search |
| **⌘K** | Open the Command Palette |
| **⌘A** | Select all visible items |
| **⌘← / ⌘→** | Slower / faster playback; previous / next item for other media |
| **⌘⇧← / ⌘⇧→** | Select from the current item to the first / last |
| **⌘,** | Open Settings |
| **⌘W / ⌘Q** | Close the window / quit Louppe |
| **Esc** | Close a result panel, cancel a scan or clear the current selection |
| **⌘⌫** | Trash selected items without a dialog; asks first for a camera or Apple Photos |

When macOS Keyboard Navigation is on, Tab and Shift-Tab move focus between
controls. Use **G** to switch views.

## Interface languages


Louppe follows macOS language preferences and per-app language settings, with
English fallback. Spanish, Simplified Chinese, Hindi, Portuguese, and Arabic
are bundled; Arabic uses right-to-left layout. Restart Louppe after changing
its language. Keyboard shortcuts, filenames, and portable XMP values stay the same.
