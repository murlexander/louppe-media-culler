# Louppe: backlog

What is still open for Louppe on the Mac and on iPhone and iPad, 2 January 2027.

- **Mac:** 1.16.0 is out as a download. The App Store still has 1.15.0, and 1.16.0 waits for Apple's review there.
- **iPhone and iPad:** 1.0 waits for Apple's review since 2 January. It isn't public yet.
- **Next Mac update:** the code cleanup, speed and subtitles in the player bar, and a few fixes. All of it is in open pull requests.

[Next update](#next-update) · [Mac](#mac) · [iPhone and iPad](#iphone-and-ipad) · [Both apps](#both-apps) · [Needs Alex or hardware](#needs-alex-or-hardware) · [Later and ideas](#later-and-ideas) · [Decided, don't reopen](#decided-dont-reopen)

**How to use it.** In each part, what helps most with choosing photos comes first. An agent can start anything under Mac, iPhone and iPad, and Both apps, unless the item says otherwise. Check first that it is still true, and reproduce a suspected fault before changing code. Nothing under “Later and ideas” starts without Alex's yes. Delete an item when it is done; git and the [changelog](mac/CHANGELOG.md) keep the history. AUD numbers never change. The website has [its own backlog](https://github.com/murlexander/louppe-website/blob/main/BACKLOG.md).

## Next update

The pull requests build on each other, in this order. Merging them needs Alex's yes, and the release needs another.

| Pull request | What it does |
| --- | --- |
| [#7](https://github.com/murlexander/louppe-media-culler/pull/7) | Every check runs as a normal test |
| [#8](https://github.com/murlexander/louppe-media-culler/pull/8) | One source folder per feature, old reports gone |
| [#9](https://github.com/murlexander/louppe-media-culler/pull/9) | Marks, selection and undo in short files |
| [#10](https://github.com/murlexander/louppe-media-culler/pull/10) | Copy, export and save in short files, and three rare faults fixed, one of them with a card pulled during a save |
| [#11](https://github.com/murlexander/louppe-media-culler/pull/11) | One file per panel and sheet |
| [#12](https://github.com/murlexander/louppe-media-culler/pull/12) | Folder scan, decoding and Apple Photos split by subject |
| [#13](https://github.com/murlexander/louppe-media-culler/pull/13) | Fewer tests: the ones that catch costly faults stay |
| [#14](https://github.com/murlexander/louppe-media-culler/pull/14) | One short page of rules per source folder |
| [#15](https://github.com/murlexander/louppe-media-culler/pull/15) | Choose speed and subtitles in the player bar, without opening Info |
| [#16](https://github.com/murlexander/louppe-media-culler/pull/16) | Thumbnails you saw last stay in memory in large folders |
| [#17](https://github.com/murlexander/louppe-media-culler/pull/17) | File work no longer stops when another app takes a file's name just before Louppe does |

Before its release:

- [ ] **Green tests on GitHub.** Only #13 still fails, in two tests that pass in other runs of the same code. Find out whether the app or the test is at fault before changing either.
- [ ] **Not slower than 1.16.** Compare the whole stack with 1.16.0 on a quiet Mac: opening a folder cold, which measured 4 to 6% slower inside the noise, then scrolling and stepping with the new thumbnail memory.
- [ ] **Try it in the running app, with the desktop handed over.** Held arrows in Browser and Grid, the change to the sharp picture, panning at 100% across photos, and the zoom control while stepping. Glass over photos, menus, typing in the Command Palette and in Filter, Esc, and result panels. The player bar with its two menus, pinch, scrolling, VoiceOver, a camera and Live Photos. In Filter's camera, duration and video parts, type an impossible range and leave the field: the last valid value returns.
- [ ] **X-T50 on the cable.** Stopping Clean Up on a camera changed on 28 December. `LOUPPE_REAL_CAMERA=1 Scripts/test.sh --filter CameraFolderTests` only reads.
- [ ] **Sparkle 2.11.1.** It fixes a published fault in delta updates. Louppe ships none, so nobody is at risk, but the next release takes it.
- [ ] **Version and texts.** Bump `VERSION` and open the changelog entry. For the player bar: “Choosing the playback speed or subtitles is quicker: both are now buttons in the player bar, so you don't have to open Info. A file with several audio tracks has them in the subtitles menu.” If the mobile app is public by then, take the line that it is coming out of Alex's letter (`SupportLetterView`).

Then follow [the release steps](mac/Docs/UPDATES.md#release) and [the checks by hand](mac/Docs/RELEASE_CHECKS.md).

## Mac

### Marks and files

- [ ] **Newer marks can lose when two Macs share a card.** On opening, the copy that was saved more often wins. A Mac that saves only to its backup, because the card is away, counts on without seeing the card, so its older marks can beat newer ones from the other Mac. Reproduce it, then decide: offer both, or merge per photo.
- [ ] **Older stars can win after a new export.** A photo has stars in a folder and in its subfolder's own session, and is then exported again. If the parent is opened first, its older stars win and the newer ones don't return. Found by reading the code on 1 January, not reproduced.
- [ ] **Undo after Clean Up says too little when photos don't come back.** Three separate gaps:
  - Any failed check counts as missing: a changed attribute, an unreadable Trash, an ejected drive. The notice says the photos may have been deleted, so someone could empty the Trash and lose them. Say that some may still be there, also for one half of a RAW and JPEG pair, and ignore a change of only the status-change time.
  - They can't be tried again, because the undo history is cleared. A photo put back by hand returns without its marks.
  - If the undo ends in recovery, nothing says that photos are missing.
- [ ] **Two spellings of an accented name may share their marks.** Suspected only: a folder that holds both spellings and is opened through a link could give both files one ID. It needs a volume that keeps both, such as an exFAT image.
- [ ] **A taken name can block all file work after a crash.** It happens when the planned name then belongs to a folder, a symbolic link or a hard link to the same photo, or when another app took it before Louppe reached that file. File work stays blocked until **Keep Files As They Are**, and a moved original keeps its hidden name. Recovery must go on refusing two paths to one file, because that prevented a wrong deletion on a damaged exFAT volume. A journal from 1.16 or older can't show whether the file is Louppe's own copy.
- [ ] **Copy gets stuck where deleting is denied.** If a photo or the destination folder has a “deny delete” access rule, Copy can neither finish nor remove its hidden `.partial`. Later file jobs stay blocked until **Keep Files As They Are**. No original is at risk. Locked photos had the same fault, fixed in 1.16 (`setLock`).
- [ ] **Folders in iCloud can still ask for a rescan for nothing.** Copy, Move, Rename and Organize compare the exact status-change time of the scan, and pins and `DirectoryBinding` the folder's creation date. iCloud can change both.

### Choosing faster

- [ ] **Folder name in the window title** (Alex, 29 December 2026: worth doing). Long names stay readable, and the Window menu, Mission Control and VoiceOver name the folder. Today the toolbar draws the name and counts itself.
  - The title is the selected subfolder, else the opened folder or the Photos batch. The subtitle has the counts and the save status, with “Not saved” and “Check saving” first so they are never cut off. While a folder opens, it shows the progress.
  - Keep the breadcrumb row, the Browser and Info pill, the Map button, and the places of Filter and Sort. The name stops being a button, so closing the folder and Review tips need another place.
  - Start from `main`; the November prototype is gone. Show Alex pictures at normal and narrow widths, in Arabic and while opening, before merging.
- [ ] **Fujifilm RAW on a cable: show the small picture first.** Grid waits for each RAF's full preview, about 0.17 s a photo on USB 2, though the small one in its header is already read. Needs the X-T50.
- [ ] **Some RAW photos show no picture.** macOS can't decode 21 of 256 test files, among them Phase One, Leaf, Samsung NX, Sigma and high-resolution Olympus files. Twelve hold a JPEG preview. Check whether Louppe shows it, and show it if not.
- [ ] **The player bar covers subtitles** when the video fills Gallery's height. `textStyleRules` doesn't move an MP4's own subtitles. Seen in a 900 × 560 Gallery, also in 1.16.
- [ ] **Photos on a slow drive can wait behind the scan.** `RAWEngine` lets a RAW be read out of turn after 2 s in line, so a drive that needs 50 ms or more per read has several read at once, as before 1.16. Time the read that holds the lock instead, and serve the others in order.
- [ ] **A short stop when a large archive is ready.** Opening 16,848 known JPEGs on exFAT blocks the window for about 250 ms. SwiftUI builds the whole view then: Grid 105 ms, Folders 90, toolbar and the rest 54, Info 40. No single part is a small fix, and reusing the grid's cells made it 60 ms slower.
- [ ] **JPEG XL is slow.** ImageIO needs 225 ms for a 40-megapixel photo and about 200 s of processor time to check 1,000. Two ideas: libjxl (about 100 ms, 2.4 MB more, and it would read untrusted files), or an estimate from the camera's small picture, which moves the dark and bright shares by up to 2.5 points.
- [ ] **File jobs with XMP are slow in one big folder.** Moving 4,000 files takes about 6.4 minutes, as in 1.14, because each family looks through the whole folder again. Measure with `Tests/run_xmp_job_cost.sh`. Idea: one look per folder and batch, with a kqueue watch on the checked folder and a full new look after any event, on local APFS and HFS only. Ship it only with at least 20% gained at 4,000 files, and keep the fresh checks and the test between families.

### Details that are wrong or missing

- [ ] **Say that a photo is locked.** Move, Rename and Organize rightly leave a photo that is locked in Finder, but the message says only that the storage stopped allowing changes.
- [ ] **Export tells people to wait when waiting doesn't help.** While recovery needs attention, it says that another file operation is running.
- [ ] **Film simulation of JPEG XL photos.** Info says “Not recorded”, though the camera stored it and the short read finds it. Show it in Info, search and filters.
- [ ] **Time zone of a RAW.** Info shows it for a JPEG but not for a Nikon NEF or Fujifilm RAF, because ImageIO leaves it out. Dates and order are right without it.
- [ ] **Two names for one photo in Apple Photos.** Info shows `IMG_4107.HEIC`, Grid and search say “Photo 1”. Find out what reading the names of a whole library costs, then use them everywhere.
- [ ] **Nikon clips over 4 GB don't open on a cable.** Nikon has its own commands for the size (0x9421) and for reading (0x9431), through `requestSendPTPCommand`. Needs a Nikon.
- [ ] **A server that doesn't answer hides changes to other pins.** A drive connected meanwhile shows only when its pin is opened. No real dead server was measured.
- [ ] **Filter's Decision row runs left to right in Arabic**, like other segmented controls.
- [ ] **Shortcuts in Settings.** Restoring one action's keys also clears the error under another's open recording.
- [ ] **A translation could crash the menus.** `MenuShortcutColumns.apply` can't take two items with the same title. No language has such a pair today.

### Upkeep

- [ ] **Remove the move of old thumbnails** (`promoteV5Thumbnail`) in the first release after 2 February 2027.
- [ ] **A speed test fails at its normal size.** `LouppeSpeedInteractionMatrixTests` passes at 1,000 photos and fails at 10,000: SwiftUI throws `InvalidTransition` (gesture phase idle → deinit) on the first long jump in Grid. Find out whether the app can hit it. If not, delete the test, because `Tests/run_feel_tests.sh` measures the same jumps.
- [ ] **`verify-louppe` has no page for Apple Photos.** Add opening a selection and Add to Album, tier B only. Then run the live pass of its maintenance steps, which needs Louppe closed or the desktop.
- [ ] **Check the installed app by clicking through it:** folders, views and playback, with a look at the screen lock, the frontmost app and the point before every event. It runs only while Alex hands over the desktop.

## iPhone and iPad

- [ ] **Photo and shooting info, as on the Mac** (Alex, 2 January 2027). See how a photo was taken without leaving Louppe.
  - Aperture, shutter and ISO first, then focal length, exposure compensation and white balance. Also camera and lens, date and time zone, film simulation, dimensions, file name, size and type. For videos, what the Mac shows for them.
  - It works for photos in the library and for those on a card or camera, where files are only read.
  - Open: where it opens from, and whether the histogram comes too. The next photo must stay instant, so read the facts after the photo is shown.
- [ ] **Finish the keyboard on the iPad** (Alex, 2 January 2027). Sort a whole card without touching the screen, with the Mac's keys. Marking, moving, zoom, play, undo, filters, share, import and delete [have keys](ios/Docs/Grid.md#keys-on-ipad) in the grid and viewer, and the menu bar lists them. Missing or unchecked:
  - Seeking in a video. ← and → go to another photo there, on the Mac they seek.
  - W for the info above, and a key that opens the filter.
  - Home, Trips, albums, the calendar and the filter menu with the keys alone. Go through each with a real keyboard.
  - F, D and the other letters while the keyboard is set to another alphabet, such as Cyrillic. The Mac can go by the position of a key.
  - The first ⌘ shortcut after the start, see the next item.
- [ ] **The first ⌘ shortcut after the start does nothing on an iPad**, the second works. Seen in 24 of 25 starts, only with the keyboard of the UI tests, so check it with a real one first. A plain key pressed before cures it, and Apple's Contacts doesn't have it. Waiting, rebuilding the menus and catching the press changed nothing.
- [ ] **Guess Location gave no place on an iPad** (Alex, 2 January 2027). Photos imported from an X-T50 got none. The cause isn't known yet, so don't write a fix. The switch is off at first and set per device, and it shows only when there is something to guess.
- [ ] **Backup cards show every photo twice.** A camera that writes the same photos to its second card shows both, and both can be imported ([Cards](ios/Docs/Cards.md#importing)).
- [ ] **A deleted half of a pair still says In Photos.** It happens when a pair is in Photos as two photos and one is deleted there. Import offers the missing file again.
- [ ] **Similar photos: turning quickly to another subject** in the same place can put both into one stack. Photos from phones have hardly been tested ([Grid](ios/Docs/Grid.md#grouping)).
- [ ] **Store pictures for iPhone Duo.** Apple asks for both displays from April 2027 ([sizes](ios/Store/README.md#pictures)).

## Both apps

- [ ] **Release both in the App Store once Apple approves.** Both are set to manual release, and each public step needs Alex's yes right before it.
  - Release iOS 1.0 and Mac 1.16.0. Apple's likely questions about iOS, with answers, are in [review-check.md](ios/Store/review-check.md).
  - On the day of the Mac release, publish the accessibility draft (Dark Interface, Differentiate Without Color Alone, Reduced Motion). Change the date in the featuring nomination, which names 14 January.
  - On the day iOS 1.0 is public, put the App Store link on the website in place of the TestFlight links: in two blog posts with their translations (`designing-photo-viewer-iphone-ipad`, `fastest-way-to-cull-photos-mac`) and on the privacy page. The nine camera guides on the website's branch `camera-guides` wait for the same day and need a yes of their own.
  - Tag the released build `ios-v1.0`.
- [ ] **Age rating.** See in App Store Connect that Apple's two new questions (Shared Location, and Dating and Relationships) are answered with No. [Apple's deadline](https://developer.apple.com/news/?id=yxkh08us) is 12 January 2027.
- [ ] **See whether people get to their photos.** Add the anonymous counts to the regular statistics. `Louppe.zip` counts new downloads and `Louppe-update.zip` counts updates. First check once that a release build of each app really sends its counts.

## Needs Alex or hardware

Only what was never checked. The checks to repeat for a release are on [their own page](mac/Docs/RELEASE_CHECKS.md). Nothing here means that the feature is broken.

- **The desktop**
  - [ ] Film the Mac's Store preview again. Four of its six scenes (open, marks, focus, map) show darker zoom and map buttons than the app has.
- **A card, a card reader or a drive**
  - [ ] Mac: pull an SD card or exFAT drive during a save, Copy and Organize, and connect it again. Accented names on exFAT and on a network drive. No real card was pulled so far (AUD-03, 06, 10, 14, 15, 18).
  - [ ] Mac: plan XMP files on a volume that doesn't say whether it tells capital letters apart.
- **A camera**
  - [ ] Canon, Nikon or Sony on a cable, for both apps. Only a Fujifilm X-T50 was tried. On the Mac also a camera that can't read from the middle of a file, one with two cards, a card with video folders, clips over 4 GB, and whether a RAW stays when its JPEG is deleted.
  - [ ] iPhone and iPad: ask the camera for its newest photos first. The option is off (`CameraDevice.swift`), and was never tried on a full card.
  - [ ] Mac: places in real files. A RAW with GPS from Canon, Nikon, Sony and Fujifilm, a Live Photo, and an Android MP4 (`©xyz`) and 3GP (`loci`). Tests use made-up ones.
  - [ ] Mac: audio levels of a real iPhone recording in spatial audio.
- **The App Store version on a Mac**
  - [ ] Map, camera, share menu and copying from an external drive inside the sandbox. They were checked only in the direct download or a test app.
- **An Apple Photos library**
  - [ ] Mac: deleting shared and synced items and bursts, which must be left out. A plain photo works. Photos that are only in iCloud: zoom, stopping a download, offline.
- **An iPhone or iPad**
  - [ ] A real tip, which costs money.
  - [ ] Marks on a new phone. Only tested with made-up names.
  - [ ] An iPhone Duo.
- **VoiceOver**
  - [ ] Mac: the map, the question about counts, Alex's letter, job panels and the new player bar.
- **An older macOS**
  - [ ] macOS 14, 15 and 26, above all the map and toolbar popovers on 14.
- **Time and measuring**
  - [ ] Mac: a long session with a large RAW folder, memory and battery (AUD-09, 29). RawCamera once stalled and crashed in October, and didn't again in 3,328 test operations.
  - [ ] Mac: RAW and JPEG photos from many cameras that may be published, with reference pictures, and memory during long use (AUD-19).
- **Other apps and people**
  - [ ] Ratings written by Louppe, opened in Bridge, Lightroom Classic and darktable. Conflicts between RAW and JPEG, and reading them again, in Capture One.
  - [ ] Someone else installs Louppe fresh and chooses real photos with it. Another programmer reads the code.
  - [ ] Native readers for the Mac app in Spanish, Portuguese, Simplified Chinese, Hindi and Arabic, and for the mobile Store text in its ten other languages.
  - [ ] The designer's final picture for the app and the website.
  - [ ] Adobe's security bulletins since October 2026, for the XMP code. The page refuses automated access (AUD-20).

## Later and ideas

None starts without Alex's yes.

### Mac

- **Mark before a large archive is checked** (Alex, 22 December 2026: not now, keep it). Yes, No and Undo would work for one checked folder and be saved once Louppe is ready. To solve first: a crash before that save loses them, and leaving needs a choice about decisions that wait to be saved.
- **Opening and Ready in the same views** (Alex, 22 December 2026: not now, keep it). Ready would update the panes instead of building them again. It can gain at most the short stop described above, and is a large change.
- **A front door to everything you already have** (Alex, 25 October 2026). Choosing photos is one part of it.
  - Look through an archive whose drive is away, from kept thumbnails, read-only, with the name of the drive to connect.
  - Search all pinned archives by date, camera, lens, film simulation, mark or name, also those that are away.
  - Go through time: years, months, shoots, photos.
  - See what on a card is missing from an archive, before the card is cleared.
  - A read-only report on an archive: RAWs without their JPEG, XMP files without a photo, empty or unreadable files, shoots that exist twice.
  - Saved searches and shoots. Collections across folders without copies. Old favorites and forgotten shoots.
  - Easier ways to show an original, open an editor and export what was found.
- **Count All, Unmarked, Yes and No in Filter** (Alex, 4 November 2026). Counts don't fit into the segments at 340 points. A row below them does, but has to follow the control when it is mirrored in Arabic.
- **A gray surround for photos in light mode** (Alex, 4 November 2026), against glare. It would change the decision for one neutral background.
- **Find blurred photos** (an early user, 11 October 2026). Compare sharpness within a burst and say where it is unsure. Low detail and blur on purpose are the hard cases.
- **Filter by any detail of a file** (a user, 20 October 2026). It needs a list of fields, typed values and an index, without reading files again for each change.
- **Compare shots of a burst** with the same crop and zoom, inside Gallery and Info, without a new screen.
- **Check details in Info:** a region you choose, later faces and subjects.
- **Quality cues for video and sound** that lead to the moment, and say how much was checked.
- **Help from a model** (research, 12 October 2026): which of two shots is better. Local first. No uploads, calls to a service or automatic ratings in a first try.
- **Copy a card and choose while it copies**, with names from a pattern.
- **Louppe chooses a first selection by itself.** Never move originals silently.
- **Go through shoots as scenes,** in the order of the story.
- **More name patterns in Rename.** Alex first shows the ExifRenamer pattern he wants. Keep the exact preview, the checks for pairs and taken names, and Undo.
- **Find marks again for copies** that were renamed or sorted elsewhere. Limit the kept history without losing open questions or the saved generation.
- **Write details into exported JPEG copies,** only with its own plan for file safety.
- **More file formats,** once a real file that Louppe can't open is at hand and macOS can read it.
- **Small things from the 19 November review:** a toolbar you can change, system motion on single icons, and the system's own drag to reorder in Rename and Organize on macOS 27, with locked levels apart.

### iPhone and iPad

- **Better onboarding.** Alex does this himself (26 December 2026), so no agent starts it.
- **Four proposals from 31 December 2026, not answered yet:** a trip opens at the last photo seen there. A video that is on the device starts by itself after 0.4 seconds. Import starts from the bar when the sheet has nothing to ask. A camera plugged in while Home is open opens by itself.

## Decided, don't reopen

### Both apps

- Louppe stays free, and no function is ever locked. On iPhone and iPad a tip of any size unlocks colors and nothing else.
- Both are called Louppe and share one App Store page.
- No TestFlight (Mac on 4 November 2026, iPhone and iPad on 2 January 2027). Apple's warning ITMS-90889 after each Mac upload is about that and is harmless.

### Mac

- One neutral background for photos, no custom ones.
- XMP export supports Capture One. More needs its own proposal.
- In Grid, photos stand on their file names, like a contact sheet (Alex, 9 November 2026). Marks and clicks follow the photo, not its square. No stars or colors under the thumbnail.
- A photo's date is the clock time in its file, not moved to the Mac's time zone (Alex, 29 December 2026).
- Opening a pin on a network drive connects the drive. With `.withoutMounting` a drive that isn't connected would count as missing (Alex, 22 December 2026).
- An exFAT drive is read in full each time. The same folder date doesn't prove the same files after it was away.
- Left as measured on 22 December 2026 (AUD-06): undoing a decision on 100,000 pairs takes about 145 ms, pausing a check of 200,000 files about 44 ms, and changing the folder restarts background work of the old one for one turn.
- No priorities for toolbar items that don't fit, and no check mark animation in Export (21 December 2026).

### iPhone and iPad

- No compare view, and no modes.
- The grid works like Apple's Photos: newest at the bottom, where it opens. RAW and JPEG are apart at first. Pinching keeps its many steps, without a menu for photos in a row. All buttons of the grid are at the bottom, and the filter button becomes the menu.
- No tips or how-to lines on the screens, and no Show All buttons on Home.
- No doesn't skip the other file of a RAW and JPEG pair. A tap on a lit Yes or No takes the mark away and stays on the photo.
- Holding a photo: Delete at the left, No and Yes at the right.
- Delete Unmarked appears only after at least one Yes.
- Marked photos have no order and no numbers. There are no stars, and no Store subtitle promises them.
- Marks are temporary. They don't sync between devices or with the Mac.
- Cards and cameras are only ever read.
- No People on Home, because Photos gives apps no access to them.
- No recording of a camera for Apple's review (2 January 2027).
