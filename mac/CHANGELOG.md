# Version History

## 1.16.0 (21) — 2026-12-22

Hey, Alex here. Louppe 1.16 gets you to your best photos faster. You wait less in big folders, choose straight from a camera on a cable, and find the photos from one place on a map.

- Cull straight from a camera on a cable. A camera that doesn't appear as a drive, such as a Fujifilm X-T50, now shows on the start screen beside your drives. Click it and its photos open like any folder; nothing is copied to your Mac first. Louppe reads only the part of a RAW file that it needs to show the photo, and shows a JPEG's own small preview until the whole file has arrived. Your ratings stay on the Mac and are there the next time you connect the camera. Export copies your picks to a folder. Clean Up works on cameras that let a computer delete photos: each one goes to the Mac's Trash as a copy before it is deleted from the camera. What a camera can't do is grayed out. This works with any brand that offers its photos over USB; the user guide lists the camera setting for each.
- See when a cable or port holds back a camera or drive: the start screen marks it “Slow connection”. Rest the pointer on it to read what helps, such as a USB 3 or USB-C 10 Gbps cable.
- Show or hide the two side panels from one place: the Browser button (Folders in an archive) now sits beside Info at the right of the toolbar, in one shared control.
- See Gallery, Grid and Map as three equal views: on macOS 27, the thin line beside Map in the toolbar is gone.
- Move, mark and filter faster, most of all in large folders. In a 17,000-photo folder, with an arrow key held down, the next photo follows about 10 ms after each press instead of 74. Yes or No in Gallery takes 15 ms instead of 128, a click in Grid 15 ms instead of 58, and turning a filter on or off 17 ms instead of about 180. Measured on an M2 Pro Mac.
- Open folders sooner. A 17,000-photo folder you have opened before is ready in 0.7 seconds instead of 1.5 and uses about 200 MB less memory. The first time, a folder of that size on the Mac's own drive is ready in 2.3 seconds, less than half the time of my last test version. Exported JPEGs with captions or keywords open in about half the time the first time. A folder of 540 Nikon RAW photos on the Mac's own drive is ready in 0.5 seconds the first time instead of 0.9.
- See the sharp photo sooner after you click another one, and go back to 100% without waiting for the photo again. Search in Filter answers 50 ms after the last letter instead of 150.
- See Nikon RAW photos and 24-megapixel JPEGs sharp in about 90 ms after you jump to one, instead of 180. Hold an arrow key at about 13 photos a second, and most of them now turn sharp as they pass; before, almost none did.
- Delete photos and videos you don't want from an opened Apple Photos library with Clean Up. Louppe asks first, then macOS asks too. They go to Recently Deleted in Photos, where you can bring them back.
- Zoom into an Apple Photos picture, and it turns sharp in place, as a RAW file does. Louppe loads the full file by itself; the bar with “Open Original Detail” above the photo is gone. A video plays with one click.
- Allow iCloud downloads once, when you choose what to open from Apple Photos. One choice, Download from iCloud, replaces two switches. If you had only one of them on, Louppe asks again.
- See what Louppe may use, and take it back, in the new Settings → Permissions: Apple Photos, folders and cameras, Apple’s map and anonymous stats.
- See the file name, size in pixels and place of an Apple Photos item in Info, without downloading it. Filter, Sort and Export show only what works there.
- Never check a list of old decisions again. When another app writes a location or caption into your photos, Louppe keeps their marks by itself. After a new export under the same name, stars and color labels stay, and Yes or No starts fresh. Before, a window could ask you to go through hundreds of photos one by one.
- Choose photos with fewer interruptions. Louppe brings in marks from earlier folder sessions without a notice, the line over duplicates and bursts is shorter, and panels that tell you a job is done close by themselves or with Esc.
- Find your videos by camera, lens, aperture, shutter speed or ISO in Filter, as you do with photos. Info shows these too, with the picture profile, color, bit rate and sound, as far as the camera wrote them into the file. Before, Info had only the length, size and format.
- Use less battery while you choose. Playing a video takes about a fifth of the energy it did, and so does checking a JPEG for blur and exposure.
- See the ISO of Canon CR3 photos in Info. Before, it could be missing.
- Keep choosing in Grid when you start one video after another. Louppe could quit at that moment.
- Open a folder of RAW photos for the first time with less risk of a crash. macOS can crash when an app reads two RAW files at once, so Louppe now reads most of their details itself and takes turns for the rest.
- Copy and Move photos faster. In a batch of eight, each 45 MB RAW file takes about 5 ms to copy or move on the Mac's own drive. Before, copying one took 43 ms and moving one 21. Copies on that same drive share the original's storage, as in Finder, so they take almost no extra space.
- See the video's picture follow while you drag its timeline. Before, the picture changed only when you let go. The arrow keys on a selected timeline now move from the current place; before, they jumped to an earlier one.
- Copy photos that are locked in Finder; the copies are locked too. Before, Copy failed on such a photo and later file jobs could stay blocked. This version also clears that block.
- Group RAW and JPEG photos taken at the same aperture together. Before, f/6.3 could appear as two groups.
- See the shutter speed the camera stored for Nikon RAW photos taken at 0.4 seconds. Before, Louppe showed 1/3.
- See a small preview of a JPEG XL photo at once while the full photo loads. It is the one the camera stored in the file, so a photo you edited in another app can show its old look for a moment, blurred.
- Launch without waiting for a recent folder on a slow or disconnected drive. The start screen appears and the recent folders follow when the drive answers.
- With VoiceOver, an action always goes to the photo you heard. Before, if a new file arrived while VoiceOver was on a thumbnail, Mark Yes, stars and labels could go to the photo that had moved into its place.
- Keep a press on Grid's Yes or No badge with its own photo. If you slid off the badge and the list changed before you let go, the photo that had moved there could be marked.
- Show the right symbol on Grid's Play button when you start the video that is already current, pause it or reach its end.
- Open a card even when macOS can't read the name of one of its folders, which can happen with folders made on another computer. Louppe opens the rest, and a notice names the folder it left out and says how to fix it. Before, the whole card failed to open.
- See which photo, video and audio files were skipped because macOS can't read their names. The same notice names them. Before, Louppe skipped them without telling you.
- Keep using sidecar (XMP) metadata, Organize and Rename in a folder that also holds a file or folder with such a name.
- Open a folder without waiting for a pinned folder on a server that doesn't answer. If a pinned folder can't be opened, the reason appears at once and stays while Louppe checks the other pins. Your pins also appear at launch without waiting for that server.
- Stay in the folder you were last in when a pinned archive finishes opening, even if that folder was renamed only in letter case (day1 to Day1). Before, Louppe switched to All Media.
- See a folder's photos and videos where they were taken: choose Map beside Gallery and Grid, or press M. Photos close together form a group with a count that comes apart as you zoom in. Click a group to select it, then mark it with F or D like any selection. If you have moved the map away from the current photo, the first press brings it back and the next one marks it. A small bar on the group shows which part is Yes, which is No, and what is left. Show Only This Area, or Shift-dragging a rectangle, filters every view to that place until you clear it. A count shows how many items have no location and opens them in Grid. The map comes from Apple and loads only after you choose Show Map. It opens where the photos were taken, so Apple can see roughly where that is. You can turn it off again in Settings. Without a connection the photos keep their places on an empty map.
- Choose your own accent color in Settings → General → Appearance. Selection, switches, main buttons and stars change at once. Pick one of five swatches or any color from the color well; the first swatch returns to Louppe purple. Louppe adjusts the color's brightness so it stays readable in light and dark and with Increase Contrast; Yes and No stay green and red.
- App Store version: every clean finished job now counts toward the rating request (Copy, Move, Rename, Organize, Clean Up, Metadata (XMP) and Add to Album), and progress carries over to the next version. Louppe still asks at most once per version, after three jobs on two different days.
- Show only photos, videos, audio or text, or only one file type such as RAW, JPEG or MOV, from the Command Palette (⌘K): type “jpeg only”. The palette lists what the folder contains, each choice replaces the last, other filters stay on, and Show All Types brings the rest back.
- Share originals with AirDrop, Messages, Mail or another app without exporting: choose Share… from the File menu, a photo's context menu or the Command Palette (⌘K). In Export, Share… beside Choose Destination sends the items Copy would include. When a RAW+JPEG pair is included, Share asks whether to send only the JPEG or both files. Apple Photos reviews don't offer it.
- See a photo's date and time as the camera wrote them. Before, a JPEG taken in another time zone moved to your Mac's time while its RAW didn't, so the two could sort hours apart. Videos from a phone now use the time they were taken instead of the file's date. This also corrects dates in names from Rename and Organize.
- Keep saving decisions in a new folder on an iCloud-synced Desktop or Documents. iCloud adjusts the folder's creation date while it uploads; Louppe mistook it for another folder and stopped saving.
- Clean Up no longer asks for a rescan when only a file's tags, permissions or iCloud status changed. Edited or replaced files still stop it.
- Click a quality-cue icon in Browser or Grid to select its photo, as anywhere else on it; dragging the photo from there works too. The pop-up that covered nearby thumbnails is gone. Info shows the details, and resting the pointer on an icon names it.
- Close or rescan a folder without waiting on a video or audio file that hangs while Louppe reads its length and format; a few such files no longer pile up reads in the background, and some lengths and formats can stay unavailable until you reopen the folder.
- Show audio levels and the waveform for recordings with tracks in several languages, measured on the default track. If playback uses another language, chosen automatically or in Info's Audio track menu, Louppe says they cover only the default track.
- Scrub, meter and see the waveform of a video or audio file whose length Louppe couldn't read while opening the folder; the length comes from the player instead. A few videos that hang no longer hold back photo thumbnails.
- Finish checking saved decisions when a renamed photo already has a new decision of its own. The check could restart without end and keep the Mac busy; no decision was lost.
- Open a large archive on the folder you were last in, and browse its photos while Louppe finishes checking the archive. With the archive pinned, on a 17,000-photo exFAT drive the folder's first photos appeared after about 0.7 seconds instead of 4. Marking and file commands wait until checking ends, and the toolbar says so.
- Read the zoom control, video controls, and progress and result panels more easily over bright photos in dark mode; their glass is darker behind the text. The panels' small text is stronger in light and dark.
- Open only some files of a folder: select them in Finder or on the Desktop and choose **Open With → Louppe**, or drop them on Louppe. Louppe shows just those files, and their decisions are saved in the folder they are in. **File → Open Whole Folder** opens the rest.
- Picture in Picture and Full Screen on a Gallery video share one glass control on macOS 26 and later.
- Ask in a small panel at the bottom of the start screen, until you answer, whether to share six anonymous counts with Louppe: that you chose Share, your first Yes or No, a Yes or No on a later day within 30 days, your first finished job, and your first use of a camera or card and of Apple Photos. Each is sent once with only the week and whether Louppe came from the App Store or as a download. Nothing is sent unless you choose Share, Louppe works the same either way, and Settings → Permissions → Share anonymous stats changes the choice.
- See a short letter from Alex on the start screen now and then: who makes Louppe and how to help, with Leave a Tip… in the App Store version, Star on GitHub and Support Louppe in the download. People who update to 1.16 get one at the first launch, with what is new and that Louppe for iPhone and iPad is coming. After that it opens only for people who sort photos regularly, at most every six weeks, and never beside a job's result. A tip or Don’t Ask Again ends it. Louppe starts at most one such request per launch; an unanswered question about counts stays on the start screen.
- Keep letters in order while you type in a search field. Right after launch, the first letter typed into the Command Palette could jump to the end, so “airdrop” became “irdropa” and found nothing.
- In Arabic, lay out the Filter, Sort and Review tips panels right to left like the rest of the window, also when the Mac itself uses another language.
- App Store version: rating requests are at least 14 days apart.
- See the whole window while a notice is showing. A notice at the top, such as the one for a folder Louppe can't save in, covered the Browser's All/Folders switch and the filename in Info; both now sit below it.
- Read color names in Louppe's language when you copy to several folders, and errors about Photos albums too. Before, both could appear in English.

## 1.15.0 (20) — 2026-12-08

- Treat photos you haven't marked as Unmarked, a normal state rather than unfinished work. The toolbar counts Yes, and No when there are any, instead of review progress; the "Review complete" summary, the folder checkmark and Export's warning about unmarked items are gone.
- Press F or D again to make a photo Unmarked without moving on. With several selected, the key unmarks them only if all already have that decision. Holding a key never toggles, and ⌘Z undoes.
- After Yes or No, move to the next item and stop at the last one instead of jumping back to the first unmarked photo.
- Clear stars and color labels with Edit → Clear Stars and Labels…, which keeps decisions; Clear All Decisions (R) still keeps stars and labels.
- Include decisions, stars and color labels saved earlier in subfolders when you open their parent folder, and from a pinned or recent parent when you open a subfolder. The latest change wins, only the same verified file is updated, and other folders' session files stay untouched.
- Drag photos and videos from Grid or Browser, and photos from Gallery, into Finder or another app to copy their originals. RAW+JPEG pairs bring both files, and the Trash refuses them.
- Open the selected originals in Lightroom Classic, Capture One, Photoshop, Preview or each file's default app from File → Open With or an item's context menu. More than 50 files at once asks first.
- Open a photo's location in Apple Maps from Info; nothing is looked up until you click.
- Keep showing photos after another app opens them or their tags or permissions change; before, they could read as changed until the folder was scanned again.
- Show the month beside the Grid scroll bar's knob while you drag it, when sorted by capture date.
- Press P in Gallery to outline sharp, in-focus edges and see where focus landed without zooming. It works at Fit and 100%, with or without the clipping overlay. View → Focus Peaking and the focus icon in Info's Histogram header also turn it on, and the icon shows whether it is on.
- Show the clipping overlay (X) and focus peaking (P) on Apple Photos review previews without downloading the original. Before, they drew only after Open Original Detail and kept drawing with several items selected.
- Save decisions in folders whose file names contain a semicolon; since 1.7 such folders couldn't save. Renaming a photo to a name with a semicolon also keeps it selected and undoable.
- Show about eleven photos in the Browser where eight fitted before. On narrow portraits, stars and color labels sit beside the photo, always on the same side, instead of covering the Yes/No mark or the video length.
- At small Grid sizes, move stars and color labels to free space on narrow photos instead of cutting the stars short or hiding the label behind the Yes/No mark; a tile with no room beside its controls leaves out the label, then the stars. Audio tiles show Play on the waveform, with the caption below it.
- Name the folder when a card can't be opened because a folder on it has a name macOS can't read (usually one made on Windows), instead of an empty path and an unrelated file name.
- Mark a whole large folder at once without a long pause: Select All then F on 100,000 RAW+JPEG pairs took about 3 seconds and now takes about half a second, and undoing it takes half as long as before.
- Choose what Export includes from a Preset menu (Keepers, 4–5 Stars, All Selected, or Custom once you change a checkbox); the Yes, No and Unmarked checkboxes sit in a Decisions row.
- Show the progress of Clean Up, Export, Metadata (XMP), Rename, Organize, Add to Album and Apple Photos opening in one glass panel over the window. While a job runs, the window takes no clicks, keys, menus or drops until it ends; a job that finishes within a quarter second shows no panel. Result sheets shrink to what they show.
- Show clean results in the same panel. Each closes after 6 seconds; Rename and Organize offer Undo, and Metadata (XMP) and Add to Album show their counts. A result with problems opens in a sheet.
- Stop a running job with the ✕ beside its progress bar, or with Escape. Copy still asks first.
- Make Organize's round Remove button the same small size as other round buttons in sheets and popovers, line up the start screen's warning with the rest of its column, and show a centered message when Check Saved Decisions has nothing to check.
- Line up Filter's search field, Decision buttons and section dividers on one edge, with the scroll bar in the margin beside them. Filter sections slide open (at once with Reduce Motion) and keep their title row the same height open or closed. The Sort toolbar button is a circled icon like Filter's, and both fill in purple while active. The Command Palette highlights the chosen action in purple with white text, like Spotlight, instead of gray.
- Update Expat to 2.11.0 for upstream parser security fixes, keeping the existing XMP resource limits and disabled DTD and general entities.

## 1.14.1 (19) — 2026-11-16

- Explain the chosen key under the Settings keyboard map, and assign a free key to an action from there. Pointing at a shortcut lights its key; a filtered shortcut group can be collapsed. Thanks to Andrey Markin (@Mark-Life) for the keyboard map refinements in this update.
- Show audio levels for iPhone spatial-audio videos and other recordings whose extra tracks fall back to the main one.
- Fit portrait and rotated Photos videos correctly, and keep them playable when their details are slow to read.
- Keep Shift-click and Command-click selection the same while a folder opens and after it is ready. After browsing an opening folder, the first Esc no longer closes it; press Esc again to cancel.
- Keep the next keyboard-selected Grid photo in view after a decision hides the current one.
- Restore sharp 100% detail when panning away and back quickly, and free memory sooner when browsing fast.
- Keep folders you use opening quickly, even after opening many others, and keep a first scan moving while you browse.
- Step through photos in Gallery with less work per key, and decode JPEG XL photos half as often with Info open.
- Open known folders quickly after a macOS update; photo and video details refresh in the background.
- Show clipping cues soon after a folder opens: Louppe remembers earlier checks, estimates new photos from thumbnails, and measures a photo fully when you open it.
- Save the folder's session file less often while rating quickly.
- Drop the Done button from Filter and Sort: choices apply at once, and Esc or a click outside closes them. Reset is now an icon beside the title, and Sort has one too.
- Keep dialog buttons and warning actions readable when labels are long, with the close button at the far right. Selection in inactive windows is neutral grey, and VoiceOver reads Sort and Filter titles as headings.

- Let Organize move photos without XMP beside hidden or similarly named files, and move shared XMP when all its owners keep their names and move together.
- Protect XMP sidecars that another photo could own, including files added during review.
- Keep a hidden current photo out of Command-click selection and Trash.
- Refuse redirected source and destination paths in Copy and Organize, and let Copy work from a permitted subfolder of a restricted drive.
- Finish interrupted Move recovery even when an emptied source or destination folder was removed, and keep recovery pending until restored files are safely saved.
- Keep Photos originals that interrupted Copy recovery still needs, respect turned-off iCloud downloads for waiting requests, and keep file commands available while old Photos temporary files are removed.
- Keep folder pins and positions safe when saves overlap or a write is interrupted, and tie saved decisions to verified file content.
- Pair RAW files, including Hasselblad .3FR, with a same-named HEIC/HEIF or JPEG XL file when there is no JPEG. The grouped item shows its real type, such as RAW + HEIC. Thanks to 人民艺术家 (@Wanguy) for reporting this.

## 1.14.0 (18) — 2026-11-13

- Use the right singular and plural words in every language, and group large counts in Louppe's language so they are easier to read.
- Show the next photo sooner when browsing, with faster fitted previews and lower memory use.
- Keep Louppe responsive while checking folders opened from Finder, the Dock or a drop.
- Offer Try Again if a video's audio or subtitle options cannot be loaded.
- Keep Clean Up's menu commands responsive in large folders.
- Align menus, dialog actions and status messages across review, Export, Rename and Organize. Give VoiceOver clearer labels for camera settings and photo quality warnings.
- Report failed XMP sidecar checks in Export with Try Again, preserving the XMP choice until a check succeeds.
- Keep the Rename and Organize sheet title visible while files move.
- Give Sort, Filter, quality-cue and review-status popovers one surface, arrow included: no lighter arrow or seam, and legible over bright photos.

- Show the normal toolbar, Browser and Info panel while a large folder opens, with controls greyed out until all photo details load, so the view no longer jumps when review begins.
- Filter dates by Range, Year or Date in a full-width chooser; each mode keeps its choices when you switch.
- Drop the status-bar filter menu; the purple Filter button already shows an active filter. Sort now turns purple too when it differs from your default or Duplicates/Similar review is on.
- Remove brief stalls of up to 0.1 seconds while photo details load in folders with tens of thousands of photos.
- Line up Connected drives with Pinned folders on the start screen when there are no recent folders, instead of showing them off-center.
- Show a thick purple line where a dragged row will land when reordering Rename filename parts or Organize folder levels.
- Center the Grid's Play button on the video again; since 1.13 it sat near the top edge of wide clips.
- Rename Files numbers files that would share a name instead of blocking: with only Date taken, each day's files become 2026.02.20_001, _002, and so on. Unique names stay unchanged.

- Keep Undo from moving a file that another app changed or replaced after Rename or Organize.
- Offer Undo when Rename or Organize finishes with some files left unchanged.
- Keep the current photo in view in Browser and Grid after sorting or resizing the window.
- Apply a just-typed search before decisions, stars and color labels, so they never reach photos the search hides.

## 1.13.2 (17) — 2026-11-08

- Update Expat to 2.10.0 for four upstream parser security fixes, preserving the existing XMP resource limits and disabled DTD/general entities.

## 1.13.1 (16) — 2026-11-04

- Show the Photos permission prompt in Louppe's language: Spanish, Portuguese, Hindi, Arabic or Simplified Chinese.
- Show the XMP "quit and reopen Louppe" namespace-limit message in your language.
- Count thumbnail-cache files that could not be deleted and wait longer before retrying, instead of rescanning the cache after every few thumbnails.

## 1.13.0 (15) — 2026-11-04

- Update Expat to 2.9.0 for parser security fixes and Sparkle to 2.10.1, preserving bounded XMP parsing and the existing updater policy.
- Stop hostile XMP sidecars from slowing Louppe or growing its memory for the rest of the session.

- Check the chosen Export folder in the background with a Cancel button, so slow drives and large Moves no longer freeze Louppe. Routed Copy previews with thousands of files open instantly.
- Show Copy progress inside large videos and stop within moments instead of after the whole file. Skip redundant disk flushes when copying many small photos.
- Speed up decisions, stars and colors under Decision, Star or Color sorting, Select All edits and Undo in large folders; restoring saved decisions for thousands of files takes seconds instead of minutes. Decision, star and color Undo now stays within a memory limit that scales with the Mac: 256 MB up to 16 GB of memory, then about 2% of memory, at most 2 GB. Single-photo edits still keep 500 steps, very large whole-folder edits keep fewer, and Clean Up, Organize and Rename steps are never dropped.
- Keep the thumbnail cache within its 512 MB limit while Louppe is open, not just at daily cleanup. Info no longer piles up file reads when you move quickly through photos on slow cards or drives.

- Show cached pinned-folder photos before the drive scan finishes, using the existing toolbar loading indicator. Keep browsing read-only until fresh validation, preserve navigation only for unchanged files, and reuse the existing cache without copying originals.

- Browse an archive's real folder tree in Gallery or Grid without opening another session. Share the leading pane with Browser, include empty folders and subfolder counts, and remember identity-checked folder positions. Progress, file-action scopes and Clear All Decisions follow the chosen folder; RAW+JPEG pairs stay together. Hide redundant breadcrumbs when the folder tree is visible or All Media is selected. Flat folders retain the original layout, and damaged browsing memory can be reset while preserving its old files.

- Switch the leading pane between Browser and Folders in one click, expand or collapse every folder with one button, and widen the Folders pane by dragging its edge. Checkmarks show folders whose items all have a decision; empty folders are dimmed; Show in Finder opens a folder. Clicking a folder keeps arrow keys on the photos, and Louppe remembers Browser or Folders.
- Add Folders (T), previous/next folder ([ / ]) and enclosing-folder (⌘↑) shortcuts, with View menu and Command Palette navigation, including Next Unfinished Folder and jumping to a folder by name. Keep saved shortcut customizations when new defaults conflict.

- Improve accessibility of Browser/Grid collections, photo descriptions, histogram evidence and playback time. Add readable dark-mode and Increase Contrast colors, color-label names with Differentiate Without Color, and text-preview sizes up to 200%. Respect Tab navigation and expose subtitle, caption-style and alternative-audio choices in Info.

- Keep the README focused on installation and compatibility; move usage and development instructions into dedicated guides. Align localized Help with Photos review, file safety, recovery, and text previews, and link the full user guide.

- Add direct-touch Grid selection and photo double-tap actions, native tile menus for selection and decisions, and larger Fit, playback and quality-cue targets. Keep native scrolling and immediate mouse response; update Tab order automatically and respect Reduce Motion in floating glass controls.

- Split Settings into native General and Keyboard shortcuts pages. Keep shortcut groups collapsed until opened or searched, activate search on click, and refresh the equal-height keyboard’s purple highlights as bindings change. Align scope controls beside removal.

- Use native Sort pickers, search fields, shortcut Add menus, and the system Help button. Adapt floating video controls to current macOS glass with older-system and accessibility fallbacks.
- Use the current native macOS grouped-form presentation for Photos, Export, Rename, and Organize options, matching Settings while keeping actions and multiselection controls distinct.
- Unify dialog headings, scrolling content, and fixed action rows across Photos, Export, Rename, Organize, and saved-decision recovery. Align source buttons, small editing controls, color-label indicators, and accessibility feedback.

- Browse complete Apple Photos libraries or selections without staging every original. Load unadjusted review images on demand with bounded caches, local/offline fallbacks, and separate iCloud choices for previews and originals.
- Open original detail or copy exact primary originals one at a time, with cancellable downloads and the existing 5 GB staging limit. Keep preview quality, unavailable metadata, and per-item retry explicit.
- Keep separate, remembered iCloud review-image and original permissions in General Settings, with direct Settings links when an item needs access.
- Choose last week or the last seven days from Photos’ Recent Dates menu. Save decisions by asset ID across overlapping selections; Review decisions stay local.

- Add reviewed Photos items to an existing album or a new album inside a Photos folder, with exact scope/destination confirmation and verified partial results. Preserve existing memberships and originals.
- Move Choose Photos into Filter and remove the extra review header.

- Shorten Trash actions across the Command Palette, Clean Up, menus, and confirmations.

- Lay out Grid like a contact sheet: photos rest on their filenames, and the selection ring, decision, stars, color label and quality cues sit on the photo itself in Grid, Browser and Apple Photos reviews.
- Show undecided items with an open ring instead of a faint dot, and draw color labels as squares so a green or red label never looks like a decision. Empty stars in Info no longer look disabled.
- Show which Decision filter is active with a native segmented control, list Stars and Color first, and mark collapsed filter sections that are narrowing results.
- Show quality cues before the histogram in Info, move the clipping-overlay button into the histogram header, and wrap long camera and lens names instead of clipping them. Hover over a long filename to see all of it.
- Mark which decisions an Export includes with a check, not only a color. Show Command Palette shortcuts as keycaps.
- Make Rename and Organize results compact, with the file count first and an Undo button.
- Keep an undone decision when you immediately undo a Rename or Organize; Louppe now saves it before restoring the files.
- Lay out the Sort popover like Filter, with compact menus, a checkbox for groups, and plain review-group commands.
- App Store version: after three successful Copies on two different days, ask once per version for an App Store rating using Apple's standard prompt. The counters stay on the Mac; the direct download never asks.
- Align folder, rename, playback, and Info wording, and mark Clear All Decisions with an ellipsis because it asks for confirmation.
- Open Welcome at the smallest size that fits its contents; keep a larger size only after dragging a window edge, and restore the chosen review window size when reopening photos.
- Browse photos while large folders finish reading metadata, preserving the browsed position when review becomes ready. Ratings and file actions wait for complete validation.
- Keep large Grid and Browser collections bounded to the visible area, speed up camera/lens sorting, and cancel obsolete neighboring previews.
- Restore the standalone video/audio checks with the source dependencies added by the folder-opening improvements.
- Pin folders directly from Welcome without opening them, and remember their current photo and browsing position. Keep disconnected folders visible, and verify the original source when reconnecting.
- Reuse validated metadata and previews when reopening archives. Show individual photo details as they become ready while complete validation still protects decisions and file actions.
- Yield optional background work during interaction and avoid repeated native layout work while browsing.
- Find files in large folders much faster, especially on exFAT drives: on a cold 16,800-file archive, this step dropped from about 15 s to under 3 s. Skip Capture One and Lightroom cache folders, which hold previews and settings rather than originals.
- Keep pinned archives' saved photo details when other folders or test runs fill the cache. The details cache is about 13× smaller, loads about 17× faster, covers archives of up to 250,000 files, and converts existing caches without rereading photos.
- Keep cached photo details and thumbnails when macOS assigns a reconnected drive a new device number; existing thumbnails move to the new cache name without being rebuilt.
- Check each file once before showing it and once before Ready instead of about five times, pair RAW+JPEG files about twice as fast, and update the details cache after review is ready. A warm 17,000-file exFAT archive opens in about 1 s instead of 2 s. Opening a pinned folder no longer rechecks every other pin.
- Open pinned folders faster after connecting their drive: while Welcome is open, Louppe quietly reads the folder and new photos' details in the background, never writing to the drive. Recheck every file after loading remembered positions, immediately before review becomes ready.

## 1.12.0 (14) — 2026-10-21

- Prevent sideways movement in Browser and Grid, including short folders and layout changes.

- Open a media folder by dropping it onto Louppe's Dock icon or directly into
  the review window. Folder changes save existing decisions first and preserve
  the chosen window size.
- Customize single-key review shortcuts in Settings, using keyboard characters
  or physical key positions for Dvorak and other layouts. Assign several keys
  per action, narrow each key by view or media, and reuse keys only where their
  contexts do not overlap. A visual keyboard helps find assigned actions, and
  the searchable editor supports adding, removing and resetting keys. New setups
  default to physical positions; saved choices are retained. Menu hints align
  in the native shortcut column and update with changed bindings. Command and
  Shift keyboard layers reveal modified shortcuts; Export, Command Palette and
  Rescan support custom Command aliases. Related keys appear together in the
  editor. Menus, the Command Palette and Help show current keys; standard Mac
  commands and modified navigation retain their familiar behavior.
- Show Fuji film simulation in Info and filter by simulation, including
  monochrome and ACROS variants.
- Keep RAW display and decoder preferences in Settings, with a simpler Gallery
  zoom bar for Fit and magnification.
- Show a small loading indicator beside photo zoom while the full preview is
  still replacing a thumbnail. Cached previews stay ready without a loading
  flash; navigation cannot publish the previous photo's loading state.
- Simplify Rename Files with draggable filename parts and dates matching the
  Mac’s preferred format. Keep keyboard/VoiceOver reordering and the exact
  preview, conflict checks, and confirmation. Help explains how to rename keepers.
- Documented JPEG XL support and added real JPEG XL, AVIF, and WebP regression
  fixtures for scanning, thumbnails, Gallery previews, and actual-size tiles.

Thanks to Henri and Aymeric, whose reviews and feature requests helped shape
the last two updates. Send feedback and ideas to [alex@louppe.eu](mailto:alex@louppe.eu).

## 1.11.0 (13) — 2026-10-15

- Kept the welcome and scanning title centered at compact window widths.

- Audited English, Spanish, Simplified Chinese, Hindi, Brazilian Portuguese,
  and Arabic copy. Fixed malformed counters, photographic terms, translated
  product names, English fallbacks, accessibility labels, and localized export
  controls. Finder service labels now use the same catalogs. Damaged templates
  fall back safely before inserting filenames; Arabic numeric ranges retain
  their reading order.

- Replaced the bottom status strip with a floating Liquid Glass photo zoom
  control. Save status stays in the toolbar; its popover holds filter details,
  review completion, and tips. Older macOS versions retain a material fallback.
  Matched zoom glass to the toolbar height, removed the autosave explainer,
  and fixed sideways Browser/Grid scrolling caused by the scrollbar gutter,
  including short grids that previously reserved the gutter twice.
  Added checked Gallery/Grid choices and shortcut hints to the View menu,
  with compact Zoom In/Out actions for Grid. Double-clicking anywhere on the
  floating zoom control returns the photo to Fit. Menu shortcut hints also cover
  Command Palette, Rescan, Export, Undo, Clear All Decisions, and photo sizes.

- Combined Settings into one scrolling page with consistent sections, the
  link to the getting-started guide, version and update controls, and optional support.
  Clarified that Louppe is always free and open source.

- Added optional tips: Apple in-app purchases in the App Store build and the author’s Revolut page for direct downloads.

- Made Filter sections consistent, kept cue rules and a numeric burst interval
  in Settings, and aligned links under Louppe info.
- Made Filter disclosure headers clickable across their full padded rows.
  Kept the getting-started guide in Help, with one Settings link and the tips toggle
  in their own section, separate from Capture bursts.
- Added Quality cues and Capture bursts to Filter, with consistent Browser/Grid
  badges and compact values in Info. Near-white and near-black rules have
  independent thresholds and reset controls; changing rules reuses measurements.
- Made burst detection use scanned dates without hashing photos or decoding
  previews. Preserved fractional capture times, time zones, and estimated dates.
- Opened changed-file sessions without discarding earlier decisions. Identical
  copies and returning originals recover verified decisions; older sessions offer
  explicit restoration and retain recovery history. Clear All Decisions and Undo stay
  cleared when background checks finish and after reopening.
- Kept background checks bounded, paused them during file work and Quit, and
  indexed recovery lookups so ordinary decisions avoid folder-wide scans.
- Reduced pairing and review-sort work, kept Gallery loading independent of
  thumbnail backlog, and retired cancelled image requests. Moved group membership
  off the UI thread, removed background RAW dwell, cached image-check coverage,
  and made saved sessions smaller while preserving recovery and file safety.
- Reduced quality-check bookkeeping, paced remaining-folder checks with Low Power
  and thermal backoff, and kept Pause in effect until Resume. Prioritized Info
  histogram requests while background checks use utility work.
- Made large-folder Quality Cue filters faster by retaining compact numeric
  matches and updating only newly measured photos. Rule changes and replacement
  files invalidate matches; ordering, selection and physical ratings are preserved.
- Updated saved sessions to format 7 to preserve recovery history; version 1.10
  cannot open sessions saved by 1.11.


## 1.10.0 (12) — 2026-10-07

- Added Spanish, Simplified Chinese, Hindi, Portuguese, and Arabic across the
  app, including menus, Help, VoiceOver actions, and file-safety messages.
  macOS language preferences select the interface, with English fallback;
  Arabic uses right-to-left layout while shortcuts and filenames stay stable.

- Prevented oversized session saves from replacing readable ratings files, and
  kept Retry, Close, and Quit safe when saving fails.
- Checked lazy JPEG metadata against the original scanned file before and after
  reading; changed files now offer Rescan without mixing identities or decisions.
- Made scan cancellation stop the final identity pass after saved-session loading.
- Kept selected-folder access when reopening Recent folders, routing Back or
  Retry, and handing exports to background workers. Refreshed stale bookmarks
  without losing saved access.
- Refused unsupported export destinations before creating media or recovery
  records, with an APFS remedy; ExFAT source cards can still copy onto the Mac.
- Added Privacy Policy links in Help and About.
- Declared the Store category and existing local privacy API uses; verified
  Store signing identities and package payloads before replacing upload artifacts.

- Kept zoomed photos inside the Gallery pane so pinching no longer covers the Browser.

- Removed explanatory footers beneath Review and Quality Cues settings.

- Added a closable, one-time invitation for early users to email Alex their
  experience, workflow, and feature requests. Its shown status stays local.

- Added a compact RAW display choice for Apple RAW rendering at every zoom
  level, with Preview/RAW source labels and explicit preview fallback.
  The zoom slider now spans 30–400% while Fit still shows the whole photo.
- Added opt-in RAW 9 on supported macOS 27 files, bounded model preparation, explicit Retry/Apple Default remedies, and decoder-specific preview/100% caches.

- Fixed all 17 confirmed findings from the full audit: exact RAW/JPEG Clean Up
  scope, save durability and Retry, filtered selection, source-bound XMP and
  media reads, interrupted file recovery, transparent-image analysis, precise
  filters, persistent video controls, and actionable save errors.
- Made repeated-basename export planning scale with batch size; cancelled abandoned audio analysis before it delays the next recording.

- Clarified how to load saved ratings after moving or renaming a folder.
- Anchored the start-page Help button to the window's bottom-right corner.
- Added **Open in Louppe** to Finder's Services menu for a selected media folder.
- Simplified the start page. Quality thresholds are directly editable; disabling a cue retains its threshold.
- Added folder-hierarchy review in Sort, with parent folders before their
  descendants and full relative folder names in Browser and Grid.
- Added Review settings for advancement after a decision and the starting
  view, sort, and group dividers for new folders. Rating under a decision
  filter now advances without skipping the next undecided item.
- Added connected drives and cards to the compact start screen with available capacity, drive-specific folder selection, and scrollable overflow.
- Isolated the local “louppe - to review” app from the stable app's identity,
  preferences, recents, and window restoration; automatic updates stay off.

- Strengthened Move, Rename, Organize, and undo against folder-path replacement
  on standard macOS volumes.
- Moved the heavier session-save preparation off the main thread so large
  folders stay more responsive while ratings are saved.
- Improved VoiceOver labels, recovery focus, progress feedback, Reduce Motion,
  increased contrast, and long folder names without adding visible instructions.
- Added Homebrew distribution with automatic cask updates for new releases.

## 1.9.0 (11) — 2026-09-27

Read [A Proper Hello](https://louppe.eu/blog/a-proper-hello/) for an introduction
to Louppe and its approach to reviewing media.

- Made the start-page logo open [louppe.eu](https://louppe.eu/).

- Fixed the standalone video check's missing exact-path dependency so the
  complete GitHub quality workflow can run after the Copy safety changes.
- Pinned CI checkout, disabled saved credentials, added redacted credential checks and weekly action updates, and ignored local signing secrets.

- Shortened the bottom-panel save status to “Saved” or “Saving…” so it stays
  compact while ratings are written.

- Made the start window compact and accepted folder drops anywhere in it.

- Removed the explanatory text below the Info panel's star rating.

- Added read-only serif text previews for TXT, Markdown, XML, and common text
  formats, with basic Markdown formatting and clickable web/email links.

- Updated Sparkle to 2.10.0 and Expat to 2.8.5 with current security fixes.
- Made unusually complex XMP sidecars fail gracefully while keeping originals
  and unrelated metadata intact; affected media can still export without XMP.
- Bound Copy writes to the chosen folder so replacing its path cannot redirect
  exported photos; a changed destination can be selected again and retried.

- Updated the About description to say “for creators.”
- Added a working Help window, searchable shortcuts, and dismissible review tips.
- Combined filters, save status, and review completion in one bottom panel.
- Kept the bottom panel height consistent, centered photo zoom, and removed clipped QuickTime artwork from audio controls.
- Added a continuous photo zoom slider and pinch-to-zoom while retaining the
  S (100%) and A (Phone size) shortcuts.
- Fixed zoom-slider jumps and flicker when A or S returns to Phone size or Fit.
- Fixed late layout updates restarting high-resolution loading after leaving zoom.
- Fixed panning and slider response after pinching. Added drag panning and S to reset custom zoom to centered 100%.
- Replaced separate RAW + JPEG palette commands with one searchable toggle
  that explains the current mode and any temporary availability restriction.
- Made selection the default Export scope; added keeper/star quick picks, independent-rating explanations, same-drive Move guidance, and simpler editing-app options.
- Added quick decision filters, visible active filters, direct filter reset,
  a RAW + JPEG pairing choice, and preview retry and Finder actions.
- Clarified Trash No + Undecided counts, shortened first-run guidance, and added separately named local review packaging.

- Reorganized the Command Palette, improved search/aliases, showed all matching shortcuts, and added folder, search, selection, and zoom actions.
- Kept the native macOS toolbar appearance in local release builds by recording
  the current SDK version in the packaged app.

## 1.8.0 (10) — 2026-09-18

- Added ⌘F to open the Filter menu with its Search field ready for typing.

- Matched RAW + JPEG wording in Filter and the palette; kept old wording searchable.

- Simplified Organize confirmation: destinations, unchanged files, and ExFAT safety guidance.

- Added Developer ID signing, hardened-runtime, Apple notarization, stapling,
  Gatekeeper, and release-provenance checks for trusted direct downloads.

- Removed the welcome paragraph to emphasize folder selection.

- Used media folder wording for photo, video, and audio support.

- Renamed the public project/repository to Louppe Media Culler; kept Louppe app identity, preferences, sessions, and XMP namespace.

- Added Open as New Session for reused filenames with incompatible saved identities. Confirmation replaces stale decisions only; photos and videos remain untouched.

- Cached multi-selection summaries and mixed values. Inline rename follows the displayed family, cancels on content change, debounces checks, and honors Return after a successful check. Rename/Organize report partial Undo failures and singular counts correctly.

- Reported unreadable subfolders and honored cancellation during final identity checks. Similarity grouping reuses membership, counts visible members, and refreshes after reanalysis.

- Standardized popover/sheet spacing and purple primary actions. Export keeps controls visible; Rename and Organize scroll long previews and conflicts.

- Moved single-file rename into the Info filename, replacing its File-menu/palette entry. Batch rename remains in multi-selection Info and the palette.

- Added stem-only Rename with metadata/sequence batch parts and exact previews. RAW+JPEG/XMP families follow; extensions and contents stay unchanged. Collisions, false pair stems, ambiguous sidecars, and .acr companions block Rename. One ⌘Z restores names during the open session; journals support interrupted recovery and preserve ratings/current item through rescan.

- Made Organize setup and confirmation scrollable, with stable controls and wrapping/truncated paths.

- Added RAW-only/JPEG-only Trash for unambiguous pairs via Clean Up or ⌘K, within All Media/Filtered/Selected. Standalones and XMP stay untouched; the retained file stays in the session. One ⌘Z restores the batch.

- Added All Media, Filtered, and Selected Export scopes for Copy, Move, XMP, and routed Copy; decisions/stars/colors narrow them. Clean Up also uses All Media wording.

- Added in-session resume, Gallery seeks of 0.5 seconds (←/→) or 5 seconds (⇧←/⇧→), J/L navigation, K playback, and ⌘←/⌘→ speed changes. Video/audio support 1×, 1.5×, 2×, and 2.5×; Info follows native speed. Video keeps its brightness and gray surround when controls appear. The palette includes matching transport actions.

- Added per-channel dBFS meters with green/orange/red zones, audio waveform/playhead, and video resolution/frame-rate/codec filtering and sorting.

- Added a sandboxed Store product with selected-folder bookmarks, no standalone updater, and no-tracking manifest. Release checks reject missing entitlements, malformed privacy data, or Sparkle. Packaging/checklist cover Apple signing and submission.

- Added native audio review: macOS audio formats, duration/codec metadata, tiled waveforms, Gallery/Grid playback, filters/sorting, ratings, and export.

- Changed Copy/Move progress to transferred bytes, with moved/total sizes for large media.

- Added confirmed Stop Copying; unexplained cancellation is logged/reported as an app issue.

- Fixed stale-scan Clean Up warnings: report affected items, move nothing, save before rescan, and require a new confirmation.

- Fixed the Clean Up confirmation so Return activates **Move to Trash**, while
  Escape still cancels.

- Added local Duplicate + Burst Groups for verified duplicates, likely similar photos, and capture times. Filters apply; grouping never changes ratings, exports, originals, or Clean Up targets.

- Added Copy-only routing by decisions, stars, colors, file types, or media types. Unmatched media stays at source. Preflight blocks overlapping/empty routes, duplicate/unsafe folders, split XMP families, and insufficient combined space.

- Added optional ISO, shutter, and clipping cues with editable thresholds and exact values/sources. Supported RAW replaces rendered estimates after bounded Core Image analysis; X remains preview-based. Cues never affect ratings, filters, sidecars, export, or files.

- Added start-screen folder drops beside Choose Photo Folder; individual files are rejected.

- Added Open Anyway for relocated legacy sessions: bind authorization to the shown sidecar, rescan, verify filenames, and migrate recognized sessions. Changed/unrelated data stays blocked.

- Added ⌘K Command Palette for export, Organize, Clean Up, XMP, filters/sort, pairing, stars/colors, and view tools. File-changing actions retain previews/confirmations. Organize by Date Taken Only uses Full date with normal scope and confirmation.

- Added Organize Source Folder for All/Filtered/Selected media. Drag folder levels for existing folder, decision, date, stars/color, camera/lens, file/media type. Dates follow regional formats; existing hierarchy can be flattened, kept at top level, or preserved. Old/unrelated folders and files remain untouched. RAW+JPEG/XMP families move together; .acr stays put. Preflight refuses filename/sidecar conflicts without overwrite or suffixes. Journals retain original folders, recover interruptions, and support ⌘Z during the open session. ExFAT uses a tested no-overwrite Foundation fallback after a reduced-crash-protection warning; only unsupported directory sync is tolerated. Other storage/errors keep the stricter POSIX boundary.

- Fixed hotkey loss after activation, sheets, or refresh. Root-window focus no longer counts as active text editing; missing macOS window objects can fall back to the exact live window number while Louppe is active. Text, other windows, and modal UI retain input.

- Routine release checks validate the new app/ZIP without comparing it to immutable v1.7.0. Publishing still requires exact archive, version, URL, length, and signature.

- Fixed the standalone native-video Quality check so it compiles the shared
  source-organization storage-safety helper used by the file-operation journal.

## 1.7.0 (9) — 2026-08-14

- Added [louppe.eu](https://louppe.eu) to the About panel and README. PNG
  histograms now exclude fully transparent pixels instead of treating them as
  black.

- Added beta XMP interoperability; verify a small batch in your editor before a large job. Pinned Adobe XMPCore round-trips Universal, Lightroom Classic, Bridge, Capture One, and darktable packets, preserves foreign edits/keywords/namespaces, and disables XML entities. Independent per-file decisions/stars/colors support Mixed pairs, batch editing, Undo, filters/sort/groups, Info, thumbnails, VoiceOver, and 0–5 keys. Export combines rating criteria with exact counts; star/color choices are multi-select. Exact sidecar plans detect casing, Unicode, and shared-stem conflicts. XMP mode previews changed values and non-RAW limits, confirms external color-label replacement, writes atomically through bounded background lanes, rejects late edits, and reports separate Created/Updated/Current/Skipped/Conflict/Failed counts. Saving ratings never writes XMP. Copy/Move optionally include sidecars: shared packets stay when a member remains, complete-family Move transfers them, application packets copy unchanged, and destination merges leave Copy sources unchanged. Media/XMP share collision names and recovery journals; conflicts can skip sidecars while media exports. Video sidecars are excluded; .acr heavy-edit companions stay at source.

- Fresh launches show RAW+JPEG separately. Optional pairing applies review/actions to both without synchronizing divergent ratings. The explicit shared-XMP resolver chooses RAW or JPEG values for both as one Undo action, rejects stale/overlapping/unsafe requests, verifies exact paths, and requires a rebuilt plan and confirmation before file work.

- Reduced 2,000-photo XMP preflight from 14 seconds to under 0.1 seconds by indexing once; selection changes cancel stale checks. Completed Move media leaves the session even if source-sidecar cleanup needs recovery. Cross-folder pairs report both skipped shared sidecars before confirmation. Copy/Move execute the exact confirmed plan and refuse late collisions. Recovery keeps completed Move groups at destination and returns incomplete groups. Failed packet creation no longer inflates existing counts; progress totals stay stable.

- Restored full-size Grid tiles and unambiguous cross-folder RAW+JPEG pairing. Native scroll indicators track fast scrolling. Hotkeys follow the live session window across lifecycle changes. The histogram clipping control is a compact purple-on-active icon.

- Fixed Quit after card ejection: new ratings save to the identity-bound local backup without recreating paths or touching replacement cards. Unchanged sessions need no extra save. Optional repair waits but cannot block Quit; new ratings require a successful folder or backup save and show the actual failure. Ancestor identities reject replacement directories/symlinks.

- Removed persistent display/lid instructions from Copy/Move progress.

- Fixed Clean Up recovery deadlock by avoiding direct sync/search of protected Trash. Intentional Trash stays trashed; incomplete paired work keeps visible evidence. Recovery pauses new file mutations while review, ratings, saving, folder changes, updates, and Quit remain available. Reconnect appears only for unavailable drives. Keep Files As They Are retires the recovery record without deleting media. Completed Move stays at destination; partial Trash Undo preserves restored originals. Rating-save locks have finite waits.

- Legacy filename-only sessions upgrade automatically when all names remain in the original folder. Missing items or unowned backups require a decision.

- Fixed interrupted Copy from removable HDDs: verified completed/staged copies survive source loss and publish during recovery. Capacity checks cross-check false Zero KB reports. Test journals are isolated. Transactions prevent automatic sleep; after forced sleep, Copy allows one minute for the same source to remount and retries an untouched file. Provenance metadata no longer rejects completed copies. Recovery verifies interrupted staged copies byte-for-byte or removes only its identified partial artifact. Notices retain the first I/O error.

- Fixed incomplete Move recovery: verify source before removing staged files; retain complete items at destination. Copy preserves verified copies when sources disappear/change; Trash rejects replacements. Recovery checks destination identities, size/timestamps, owned temporary paths, duplicates, journal/plan semantics, aliases, and protected storage paths. Commit markers bind operation IDs and raw-plan SHA-256. Copy supports distinct hard-linked names; mutations reject ambiguous hard links. Authentic legacy journals/markers remain recoverable; regressions cover rollback crashes and altered records.

- Added a cross-process file-operation/recovery lock and single-instance declaration. Active journals block new mutations until recovery or explicit retirement. Move requires the same volume, verifies sources, and uses exclusive rename without copy-delete fallback or overwrite. Cross-volume export uses Copy.

- Journal v3 preserves raw source/destination/temporary/Trash paths and exact Unicode spelling; malformed paths fail closed. Legacy v1/v2 remains readable.

- File operations verify scan-time physical identities immediately before mutation, reconcile thrown-after-effect paths, preserve replacements, stop ambiguous batches, and retain retryable journals. Plans use resolved destinations; rollbacks refresh identities, volume UUIDs survive remounts, checkpoints verify worker results, and duplicate cleanup rechecks bytes after quarantine. Mutations reject external hard links.

- Schema-4 ratings follow verified file/folder renames and retain missing originals’ decisions until return. Replacements cannot inherit ratings; relocated sessions require an exact original. Folder identity is checked before/after scanning and before applying ratings.

- Added raw-byte session conflict checks, monotonic generations, and identity-keyed backups; newest valid generation wins. External edits remain untouched. Legacy path backups are fallback only. Schema 1–3 upgrades when all names remain; missing/unowned data needs an explicit choice. Forget Missing drops obsolete decisions only; Close/Quit preserve legacy bytes.

- Serialized sidecar and backup saves across processes under stable-folder locks and revision checks. Exact Unicode paths and unreadable backups remain intact. A backup becoming readable or disappearing while a writer waits rejects the stale save.

- Added synced plans/checkpoints, media/directory flushes, full-sync commit records, and write-sync-rename-directory-sync snapshots. Failed commit markers retain journals. Cross-directory renames sync new names first; journals retire atomically before cleanup. Bounded regular-file reads reject leaf symlinks.

- Bounded/coalesced save latency and awaited newest ratings on reopen. Quit freezes mutations until cancelled. Invalid snapshots preserve both copies and show an internal-error remedy instead of futile Retry; slow-storage tests verify deferred ratings flush.

- Pairing uses exact directory/name bytes and ASCII folding only on known case-insensitive volumes. It preserves accents/Unicode spelling, treats unknown volumes as case-sensitive, and rejects ambiguous groups. Byte-exact IDs persist through selection, ratings, migration, pairing, and caches; schema 3 rejects overlapping identities.

- Scoped hotkeys/menu actions to the live session window. Text, modal UI, other windows, VoiceOver/Fn/Help chords, and unsupported modifiers retain input. Review letters survive button focus; native controls keep Space/Tab/Escape/arrows. One monitor owns Command shortcuts; unknown keys pass through during file work.

- Grid rating clicks advance once, including rapid repeated clicks. Rating/Play dragging cannot start selection; disabled controls and VoiceOver reflect rating availability.

- Removed Grid selection delay; second clicks still open Gallery. Shift/Command-click, rubber-band, rating/play controls, and focus retain behavior.

- Restored instant view switching. v5 thumbnails bind to scan identity; legacy entries migrate only with proof, corruption self-heals, and pruning is delayed. Removed extra Grid probes and retained shared Info. Thumbnails, previews, EXIF, histograms, tiles, and video follow content revisions to reject stale same-path media.

- Guarded video callbacks against stale playback generations. Starting file operations stops playback before files move.

- Release checks independently verify loose/archived signatures, identity, Sparkle, versions, and links, then compare full Contents trees.

- Omitted nonfinite, unrepresentable, or physically invalid media/EXIF numbers instead of crashing or misleading users.

- Gallery/Grid empty states distinguish intact Move destinations from Trash. Trash Undo is limited to the open session; file actions disable without targets.

- Recorded build/test/performance/launch evidence and a prioritized safety, architecture, accessibility, testing, and release audit.

- Grid clicks select; status controls cycle Undecided/Yes/No. Ratings refresh immediately after mouse, keyboard, Clear All, and Undo without recentering.

- Double-click a photo detail for true 100%; double-click again for Fit. Background clicks do nothing; S stays centered.

- Delayed analysis for transient selections, reused Browser identities/type detection/default ordering, and updated only per-file ratings. The 100,000-item rating check fell from 20.5 ms to about 0.2 ms.

- Added photo luminance histograms, near-black/white percentages, and warnings above 10%. X overlays clipped pixels in Fit/Phone/100% without whole-image allocation; video, unsupported media, and selections omit histograms.

- Pairing reprojects without rescan and caches hidden JPEG metadata after first split. Ratings remain per physical file; Mixed decisions survive splitting and block rating-based Clean Up until resolved.

- Removed the explanation below Keep RAW + JPEG together.

- Added VoiceOver filenames, media types, ratings, selection/current state, and open/rate/select actions. Toolbar icons announce purpose and state.

- Added true source-pixel 100% on standard/Retina screens with visible tiles and a 128 MiB cache. Navigation retains relative pan; S resets the next view to center.

- Added daily signed updates, background downloads, installation on quit, manual checks, and settings. Feed/archive signatures verify before extraction.

- Copy/Move pairs share collision suffixes; incomplete Copy rolls back and Stop preserves whole pairs. Active work blocks Quit, folder changes, and update installation. Destinations inside source, unwritable folders, and insufficient space are rejected.

- Added identity-bound atomic journals for Copy/Move/Trash/Undo. Launch recovery removes owned partial copies or restores originals without overwrite; unavailable drives offer Retry Recovery.

- Adopted Swift 6 concurrency checks with explicit scanner/export/video ownership.

- Made pairing deterministic across rescans and preserved case-only names on case-sensitive volumes.

- Removed the five-level scan cutoff; skipped symlink directories to prevent loops.

- Separated selected-item and physical-file counts; paired metadata shows component and total sizes.

- Added local backups, newest-valid-snapshot loading, visible save warnings, and Retry. Corrupt, mismatched, unsafe, or unsupported sessions remain untouched.

- Folder changes, rescan, pairing, Close, and Quit await the newest ratings asynchronously. Total failure offers Retry/Cancel/explicit Quit Without Saving.

- Release builds verify app/ZIP signatures, versions, Sparkle keys/framework, feed, and extraction. Publishing also checks cryptographic signatures and enclosure data.
- Added macOS 26 CI for strict Swift 6, unit/logic/scrollbar/video checks, and packaging without private updater keys. Trash round trips remain local release checks.

- Added native video thumbnails/playback, dimensions/duration, current-item playback ownership, visible loading/failure, and Grid play/pause.
- Video uses local AVFoundation formats/codecs. Undecodable movies remain visible, rateable, filterable, and exportable with a clear message.
- Added Photos/Videos, duration, and media-type filters/sort/groups, with focused metadata, pairing, cache, and playback tests.
- Fixed player focus intercepting review keys and Grid play also rating. Arrows navigate items/rows.
- Space plays/pauses video in either view; photos retain next-item behavior.
- Kept the native video view and anchored controls stable during rapid navigation.
- Fixed Browser current-item highlights after Trash/Move by following stable IDs.

- Made Clear All, batch rating, and Undo immediate in large folders; removed per-photo full refreshes and stale badges.
- Cached visible locations for constant-time navigation, range selection, prefetch, and position display.
- Moved sort/filter/group/location logic into a tested index with stable group IDs, 1k/10k/100k baselines, and signposts.
- Moved selection rules into stable-ID state; tested filtering, anchors, batch rating/Undo, and zero-match safety.
- Rescan/pairing preserve current item and selection by file ID; Undo follows the intended item.
- Fixed stale Browser badges and current-item frames by observing session changes directly.
- Browser clicks keep scroll position; keyboard review follows the current item.
- Long Browser jumps reliably center the current item.
- Added Move alongside default Copy. Move removes items from the session, keeps files at destination, and warns that ⌘Z cannot undo it.
- Export supports any Yes/No/Undecided mix. Yes-only Copy remains default; paired files travel together.

## 1.6.0 (8) — 2026-07-17

- Expanded Sort to a popover with Sort by, Order, and Groups.
- Groups follow the sort facet; Name stays continuous. Divide into groups disables them.
- Added named group dividers to Grid and Browser.
- Dates/times follow Mac region settings, including custom dates and 12/24-hour clocks.
- Added subfolder filters with counts, None for root files, and Subfolder sorting.
- Showed Browser toggle only in Gallery; Q does nothing in Grid.
- Gallery ↑/↓ moves between items; Grid retains row navigation.
- Placed collapsed Subfolders below File types.
- Parallel EXIF reads made benchmark scans nearly 3× faster.
- Separate thumbnail decoding roughly doubled Grid loading speed without delaying Gallery.
- Removed per-key scrollbar layout and group-divider overhead.
- Repaired logic-check compilation after Sort changes.

## 1.5.0 (7) — 2026-07-15

- Expanded filtering with automatic date and exposure ranges, specific capture
  dates, aperture, shutter speed, and ISO controls.
- Added sorting by every available filter facet, with capture date as the
  default.
- Made Specific Dates open its checklist directly.
- Added All Photos, Filtered, and Selected scopes for rating-based Clean Up.
- Added a complete multi-selection summary to the Info panel.
- Refined disclosures, toolbar, thumbnails, and persistent scrollbars.
- Improved Grid scrolling performance and added confirmation before clearing
  many ratings.
- Added Cancel Scan/Escape to discard partial scans and return to start.
- Showed folder name, path, and localized running count during scanning.
- Prevented rating/selection-based Clean Up of hidden items when filters match nothing; reduced repeated filter work.

## 1.4.0 (6) — 2026-07-15

- Hardened scanning, filtering, caching, persistence, and Clean Up performance.
- Refined the metadata panel and Clean Up confirmations.
- Renamed the primary views to Gallery and Grid and simplified the toolbar.

## 1.3.0 (5) — 2026-07-14

- Added recoverable Clean Up actions that move files to the macOS Trash.
- Added multi-selection and batch rating.
- Added Undo for ratings and Clean Up operations.

## 1.2.0 (4) — 2026-07-13

- Added photo sorting.
- Added camera and lens filtering.

## 1.1.0 (3) — 2026-07-12

- Added Louppe's purple brand accent throughout the interface.
- Expanded file filtering and polished loading and About behavior.

## 1.0.1 (2) — 2026-07-12

- Replaced the app icon with the glyph-only design on a system-standard
  background.

## 1.0.0 (1) — 2026-07-12

- First public Louppe release.
- Established the native macOS photo-culling workflow and Louppe identity.
