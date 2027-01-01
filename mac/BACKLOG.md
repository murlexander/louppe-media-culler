# Louppe for Mac: backlog

Updated on 29 December 2026. 1.15.0 (20) is published on GitHub, Sparkle, Homebrew
and the App Store. 1.16.0 (21) is on `main` and on hold until Alex says when.
Finished work is in [CHANGELOG.md](CHANGELOG.md); this backlog holds unfinished
work only.

[Release 1.16](#release-116) · [Agent work](#agent-work) ·
[Manual acceptance](#manual-acceptance-needs-hardware-or-alex) ·
[Later and research](#later-and-research) ·
[Decisions already made](#decisions-already-made) ·
[Release procedure](#release-procedure)

[App guide](Docs/DEVELOPMENT.md) · [Website backlog](https://github.com/murlexander/louppe-website/blob/main/BACKLOG.md) ·
[release and audit records](Docs/Archive/)

Keep audit IDs (AUD-…) stable and each task in one list. Delete an item when it
is done. Check current code and reproduce suspected bugs before changing
behavior. Implementation alone does not close manual acceptance. Research notes,
publicity plans and CAS notes stay in Obsidian.

## Release 1.16

On hold (Alex, 29 December 2026): he will say when. Follow the
[release procedure](#release-procedure); these are the steps only 1.16 needs.

- [ ] **Build.** No 1.16 build was ever uploaded, so build number 21 is free. Build, sign and notarize from `main`. The changelog is dated 2 January 2027; correct it if the release moves. The GitHub notes are ready in `dist/release-preparation/1.16.0-21-2027-01-02/texts`.
- [ ] **Website first.** Branch `site-1.16` (worktree `~/.push-worktrees/louppe-site-116`) holds only page text: features, and the privacy page with the map and the usage counts. Merge website `main` into it, set the privacy date, go through “Louppe 1.16 copy” in its `BACKLOG.md`, and publish it before the app, so “What’s sent” opens the finished page. Three things changed since. The privacy page and `llms.txt` say what Louppe does in Apple Photos: add that Clean Up moves items to Recently Deleted (`templates/privacy.html`, `content/translations.json`, `llms.txt`). The speed line's numbers are now 15 ms for Yes or No in Gallery and 17 ms for a filter, not 27 and 25. The privacy page's sentence on “Allow iCloud Review Images” and “Allow iCloud Originals” becomes one permission, in all languages: “under Settings → Permissions, Download from iCloud lets Photos download photos and videos that aren’t on this Mac when you view, zoom, play or copy them”; the 5 GB part stays.
- [ ] **Usage counts.** The Worker and database at `louppe-counts.alex-markin.com` are live with all six counts; the read token is in Keychain `louppe-counts`/`read-token`. In App Store Connect, set the privacy answers to Product Interaction, Analytics, not linked, no tracking, and paste the review notes, which cover the counts and `network.client`. Then update the `louppe-stats` skill: add the app counts; `Louppe.zip` counts installs, `Louppe-update.zip` counts Sparkle updates.
- [ ] **App Store Connect.** Use the 1.16.0 draft (release type manual). Its 11 locales still hold the 1.15 text: fill all 15 from `Docs/app-store-1.16/metadata.json` when the build is there. Polish, Korean, Italian and Dutch are new; the US name test waits for the next version. The review notes are in `Docs/app-store-1.16/review-notes.txt`, the sample media in `dist/release-preparation/1.16.0-21-2027-01-02/store`, the signed-build checks for the map in `~/Documents/code/Codex/2026-12-23-bold-push/louppe-growth/release-1.16-map.md`, whose listing text is out of date.
  - The age rating answers are due 15 January 2027. A featuring nomination names 14 January; if the release moves, change its date.
  - Declare Dark Interface, Differentiate Without Color Alone and Reduced Motion for Mac. Leave out VoiceOver, Voice Control, Sufficient Contrast, Captions and Audio Descriptions until someone tests them.
- [ ] **Store pictures.** The preview video and the first screenshot (11 locales) are in the draft, made from `e82941d6`: `media-library/2026-12-26-store-preview/exports/`. Checked against `dbf2a832` on 2 January: the 11 screenshots are still true. The video is not in four of its six scenes (open, marks, focus, map), because the zoom control and the map's buttons were darker then. Film it again from the release commit with the desktop handed over, as the README there says. First point `app` in `scripts/build_capture.py` at `store-film/mac`, because the package moved. Check both again if the toolbar, Gallery, Grid, Map, Filter or Export changes before the release. Replace only screenshot 1 and keep the subtitle “Rate & sort RAW, JPEG, video”.

## Agent work

- [ ] **Folder name in the window title (Alex, 29 December 2026: worth doing; from the 19 November review).** Today the window has no title and draws the folder name and counts in the middle of the toolbar.
  - The title is the selected subfolder's name, else the opened folder's, or the Photos batch title. The counts and the save status are the subtitle; “Not saved” and “Check saving” come first, so they never get cut off. While a folder opens, the subtitle shows the progress.
  - What it gives: long names stay readable, and the Window menu, Mission Control and VoiceOver name the folder.
  - Keep the breadcrumb row, the Browser and Info pill, the Map button, and the places of Filter and Sort. The folder name stops being a button, so closing the folder and Review tips each need another place.
  - The November prototype predates the Map button and the pill and was deleted. Start again from `main`, and show Alex pictures at normal and narrow widths, in Arabic and while opening, before merging.
- [ ] **Louppe for iPhone and iPad: finish its App Store release.** Upload and submission each need Alex's yes. Open: the final build, screenshots in the draft, and a real tip on a device. Steps: `../ios/Store/README.md`. In the first Mac release after that app is out, drop the support letter's line about it.
- [ ] **Time zone of a RAW in Info.** Info shows a zone for a JPEG but not for a Nikon NEF or Fujifilm RAF, because ImageIO leaves the offset out although the file holds it. Dates and order don't depend on it.
- [ ] **A copy that inherits “deny delete” blocks later file jobs.** When a photo or the destination folder has that access rule, Copy can neither publish nor remove its hidden `.partial`, and recovery stops with “Permission denied” until **Keep Files As They Are**. No original is at risk. Locked photos had the same fault, fixed in 1.16 (`setLock`).
- [ ] **Say that a photo is locked.** Move, Rename and Organize leave a Finder-locked photo in place, which is right, but the message only says the storage stopped allowing changes.
- [ ] **Small pictures first for Fujifilm RAW on a cable.** Grid waits for each RAF's full preview, about 0.17 s a photo on USB 2, though the small one in its header is already read. Needs the X-T50.
- [ ] **Remembered-folder opening, checks.** On the real exFAT archive (read-only) and live in light and dark; VoiceOver on its disabled "All Media › folder" row (the chevron is hidden; the row isn't checked), on the Folders pane's path (read as one value), and on the toolbar status (both lines once, no announcements while the count changes). Design: [folder-first brief](Docs/Archive/2026-12-15/ARCHIVE_FOLDER_FIRST_2026-12-15.md).
- [ ] **Warm-open stall at Ready.** A warm, pinned open of 16,848 JPEGs on FSKit exFAT blocks the main thread 250–257 ms at Ready. Of that, 216–218 ms (`readyViewSwap`) is SwiftUI building and laying out Ready's tree: about 105 ms for Grid (27 new cells), 90 ms for the Folders pane, 40 ms for Info, 54 ms for the toolbar and the rest. No single view costs enough for a small fix, and reusing the opening grid's cell hosts made it 60 ms slower.
- [ ] **XMP job cost, later.** Census visits grow with families × folder size (4k flat-folder Move ≈ 6.4 min, as in 1.14.0). Whole-job runner: `Tests/run_xmp_job_cost.sh`. Candidate design: one census per directory per batch with a kqueue change proof on the verified descriptor and a full re-census on any event; local APFS/HFS only. Ship only with a confirmed ≥20% 4k flat-folder gain, keeping fresh descriptor-bound checks and the between-family regression.
- [ ] **Verify** stereo/APAC fallback analysis with a real iPhone spatial recording; sandboxed Copy from a granted external-drive subfolder; XMP planning on a volume with unknown case sensitivity.
- [ ] **Pins on an absent server.** A real dead server isn't measured. While one pin doesn't answer, a change to another (its drive connected, for example) shows only when that pin is opened.
- [ ] **`verify-louppe`:** add an Apple Photos feature file (opening a selection and Add to Album on the progress panel; tier B only) and run the live pass of the maintenance procedure, which needs Louppe closed or a handover.
- [ ] **Smoke driver for the installed app:** folder click focus, view switching and playback, checking screen lock, frontmost app and point ownership before every event. Runs only when Alex hands over the desktop.
- [ ] **Usage counts Worker, with its next deploy:** rate-limit IPv6 callers by /64 prefix, not by single address.
- [ ] **RAWs on a slow drive read in line.** `RAWEngine` lets a read go ahead after 2 s in line, so on a drive that needs 50 ms or more per read, a few RAWs are read at the same time, as all were before 1.16. Time the read that holds the lock instead, and serve the others in order, or the shown photo waits behind a scan.
- [ ] **RAWs macOS can't decode.** 21 of 256 test files, 12 of them with a JPEG preview inside. Check whether Louppe shows that preview, and show it if not.
- [ ] **Film simulation of JPEG XL photos.** Info says “Not recorded”, though the camera stored it and the short read finds it. Show it in Info, search and filters.
- [ ] **JPEG XL on newer decoders.** ImageIO needs 225 ms for a 40 MP photo and about 200 s of CPU to check 1,000 of them. Two ideas: libjxl (about 100 ms, 2.4 MB more, and it would read untrusted files), or an estimate from the camera's small header picture (moves the dark and bright shares by up to 2.5 points).
- [ ] **Tests leave settings files behind.** Many suites make a `UserDefaults` suite with a random name, and macOS writes its file even after `removePersistentDomain`. About 1,000 a day pile up in `~/Library/Preferences`. Give the tests one shared helper that also deletes the file.
- [ ] **A speed test fails at its default size.** `LouppeSpeedInteractionMatrixTests` fails at its 10,000 photos (passes at 1,000): SwiftUI throws `InvalidTransition` (gesture phase idle → deinit) on the first long Grid jump. It fails the same on 9cfa62e0. Find out whether the app can hit it; if not, delete the test, because `Tests/run_feel_tests.sh` measures the same jumps in the whole app.

## Manual acceptance (needs hardware or Alex)

These are verification gaps, not evidence that each area needs new implementation.
None counts as passed until run in its stated environment. Owner: **Alex** unless noted.

### 1.16 map view checks

- [ ] **Apple's map in the signed Store build:** after Show Map, tiles load inside the sandbox with the current six entitlements. Owner: agent with the signing identities.
- [ ] **Live map, light and dark:** pinch, scroll and double-click zoom, zoom buttons, quick clicks on neighbouring pins, Shift-drag, and how groups come apart. Press F in a steady rhythm for half a minute with “advance after decision” on: every photo glides in and every pin stays on its spot. Offscreen captures can't show MapKit's own drawing or motion.
- [ ] **Muted light map:** the white sheet lies under the town names and has no seam at the date line. Captures only imitate it.
- [ ] **Connection lost and restored:** the notice appears with Wi-Fi off and goes when tiles load again.
- [ ] **VoiceOver:** order of the pins, a group's label, decisions and actions, the notice about an item without a location, the count of such items.
- [ ] **Location in phone and camera videos:** a real Android MP4 (`©xyz`) and 3GP (`loci`). Tests add these tags to generated files.
- [ ] **Location in real camera files:** a Canon, Nikon, Sony and Fujifilm RAW with GPS, and an iPhone Live Photo pair. Tests use small generated files with made-up places.
- [ ] **macOS 14:** the first map opening and the muted map style.
- [ ] **Translations:** the map strings in Spanish, Simplified Chinese, Hindi, Portuguese and Arabic, reviewed by a native speaker.

### 1.16 checks

- [ ] **Usage counts end to end:** a release build (direct and signed Store) sends each of the six counts once to the deployed Worker, and Don’t Share sends nothing. Owner: agent with the Worker deployed.
- [ ] **Signing with Xcode 27.3:** a Developer ID build and a signed Store package. Owner: agent with the signing identities.
- [ ] **Store signing:** `package_app_store.sh` accepts the six entitlements, including outgoing network and USB, with the real identities.
- [ ] **VoiceOver reading order:** the Welcome usage-counts section (heading, question with its What’s sent link, then Share and Don’t Share), the Settings switch, and Alex's support letter (heading, text, then its buttons; Return presses none).
- [ ] **Share, live:** the JPEG Only and RAW + JPEG menu on a real pair, an AirDrop that arrives, Export's sheet closing after it, and the share menu in the signed App Store build.
- [ ] **Arabic leftovers:** the Filter and Sort popovers were fixed and checked in the installed app (22 December). Segmented controls such as Filter's Decision row still keep left-to-right order, and the Review tips popover got the same fix but wasn't opened live.

### 1.15 checks

- [ ] **VoiceOver:** opening and Ready tile names, reading order and actions after scrolling; Undo after a partly failed Rename or Organize; Sort/Filter headings and focus while warning remedies stack.
- [ ] **macOS 14:** toolbar popovers, the Range/Year/Date chooser, adaptive sheet actions, inactive thumbnail selection and accessibility fallbacks.
- [ ] **Window activity and accessibility:** selection outlines while switching real windows with Increase Contrast and Differentiate Without Color, over bright and dark media.
- [ ] **Camera in the Store build:** the installed direct build opened an X-T50 on 27 December (started from T3 Code, so with its permission; the prompt on a normal launch was not checked). Still to do: open a camera, export and clean up with the build signed for the Store. A sandboxed test app with these six entitlements found and read an X-T50. Not tried in the sandbox: fetching a whole file (`download`), which only cameras without partial reads need. Owner: agent with the signing identities.
- [ ] **Recent folders and pins, live:** a drive that sleeps, is ejected and comes back while the start screen shows.
- [ ] **X-T50 after the 28 December cleanup:** stopping Clean Up on a camera changed (`CancelFlag`). With the camera connected, run `LOUPPE_REAL_CAMERA=1 Scripts/test.sh --filter CameraFolderTests`; it only reads. Owner: agent, when it is plugged in.
- [ ] **Culling on other cameras:** Canon, Nikon and Sony over PTP, one that refuses partial reads, a camera with two cards, a card with video folders, and clips, also over 4 GB. Checked only with a Fujifilm X-T50.
- [ ] **Deleting on other cameras:** whether a RAW stays when its JPEG is deleted, on Canon, Nikon and Sony. An X-T50 keeps it (26 December 2026). Louppe checks this on each camera and keeps a copy until then (`CameraFolder.partners`).
- [ ] **Nikon clips over 4 GB by cable:** Nikon has its own 64-bit size (0x9421) and read (0x9431) commands, through `requestSendPTPCommand`. Until then such clips don't open. Needs a Nikon.
- [ ] **Cards and folder switching:** Rename/Organize, Undo and interrupted recovery on an exFAT card; quick Finder, Dock and pinned-folder switching in the signed sandboxed build.
- [ ] **Displays and playback:** Retina/non-Retina display changes, resizing and full screen while photos decode; video full screen and Picture in Picture.
- [ ] **Photos portrait playback:** verify full top/bottom bars while playing and resizing portrait/rotated originals; live light/dark captures verify the paused first-frame fit.
- [ ] **Deletion from Apple Photos, special cases:** a plain photo works (Alex, 1 January 2027). Still only Alex runs these: declining changes nothing; a shared or synced item, a burst cover and a shot picked from a burst, which must be left out. An item someone else added to a Shared Library shows what `canPerform(.delete)` says there.
- [ ] **Apple Photos with iCloud, live:** zooming by pinch into a photo that is only in iCloud, taking Download from iCloud back while a video loads, working offline, the System Settings buttons in Permissions, and VoiceOver on the iCloud button. Tests and captures use a stand-in library.
- [ ] **Store Photos cache cleanup:** verify batch retirement and retry inside the sandboxed Store build; restricted-ancestor filesystem tests do not replace runtime acceptance.
- [ ] **Opening gestures:** verify native Shift/Command input through Opening-to-Ready handoff; composed tests exercise public controls and captures verify outlines.
- [ ] **Grid Play over bright video:** with Increase Contrast and Reduce Transparency, the Play triangle stays visible over the white frame in `session-grid-filmstrip-default`; the default light and dark live captures pass.
- [ ] **Live choice menus:** open the native choices inside Sort/Filter; live captures cover the toolbar popovers themselves.
- [ ] **Shortcut keyboard map:** VoiceOver and Full Keyboard Access through the chosen-key row, **Assign…** and focus returning to the key after Clear; the open Assign menu in a live capture. Keys stay 27 points high (arrows 12), below the 36-point touch target, and the map has one Tab stop per key rather than arrow-key movement.
- [ ] **100% RAW panning:** inspect recovered sharp tiles and unavailable overlays while panning away and back on real RAW media; deterministic mounted tests cover the cancellation race.
- [ ] **1.15 nested-session merge:** in the signed App Store build, a child opened alone imports nothing from its parent, and with a pin or recent on the parent (also after renaming it) it imports; in the Developer ID build an ancestor merge through a real pin raises no privacy prompt; nested sidecars on exFAT and other removable volumes.
- [ ] **1.15 drag-out:** a same-volume Finder drop copies (no modifier, ⌘, ⌥) and leaves the source unchanged; the Dock Trash refuses the drop; dragging from an inactive Louppe window leaves it behind the drop target while a plain click activates it; drag-out and Open With in the sandboxed Store build, including a reopened bookmark.
- [ ] **1.15 Open With and Maps:** Lightroom Classic, Capture One and Photoshop accept the files; Preview and Default App open them; Open in Maps shows the right point on macOS 14.0–14.3 and 14.4+.
- [ ] **1.15 touch and pointer:** one-finger Grid/Browser scrolling, Browser tap and Gallery pinch on touch hardware or Sidecar; the scroller date label with a physical mouse and trackpad, with legacy and overlay scroll bars.
- [ ] **1.15 VoiceOver, RTL and keyboard:** toolbar Yes/No totals and "Review tips"; folder rows read one count; toggle results announced on tile actions; Open With in tile menus and the Open in Maps button; the scroller reads the month without per-move announcements; Arabic toolbar totals at narrow widths and the Clean Up dialog's dual and plural forms; Full Keyboard Access reaches both clear commands.
- [ ] **1.15 macOS 14:** repeat-key consumption, the Clear Stars and Labels alert, the scroller label's material fallback and the Maps launch path.
- [ ] **1.15 translations:** native-speaker review of the new and renamed strings in es, pt, zh-Hans, hi and ar, including the color-label abbreviations (Arabic uses م ص خ ز ب, Hindi ल प ह न ब).
- [ ] **1.15 focus peaking:** live P on real RAW at Fit and 100% (high-ISO shadows, low-key portraits, soft and sharp frames), the stroke color and its dark keyline over bright, dark and purple-heavy photos, P with Clipping in a live window, the Histogram header's peaking icon live, and VoiceOver speaking "Focus peaking on/off" and "Clipping overlay on/off" on P and X; thresholds were tuned on synthetic charts, JPEG previews and three NEFs.
- [ ] **Custom accent color, in the installed app:** pick a swatch and a color from the color well while the color panel is open, relaunch, and return with the purple swatch; repeat with Increase Contrast, and with VoiceOver naming the swatches and the chosen one. Check the mix of the custom color with what macOS draws in the packaged purple (the Filter search field's focus ring, text selection, menu highlights, and the default button of system alerts such as the Clean Up confirmation). Live captures on 15 December covered Settings, Grid selection, the Rename sheet and Filter in purple, teal and mustard, light and dark; their test host has no packaged accent, so its focus ring is blue.
- [ ] **1.15 Browser filmstrip:** the 102 × 80 frames live with real thumbnails, cues and badges on portraits, panoramas and video, in LTR and RTL; Browser tap targets on touch hardware.
- [ ] **1.15 consistency pass, live:** drag the Info inspector's width by hand and with Reduce Motion; VoiceOver on the inspector, the Histogram toggles and the Export Preset menu; the Filter popover in Arabic with "Show scroll bars: Always"; sheet resizing between fitted steps on macOS 14 and 15.
- [ ] **Export result panel, live:** after a real Copy, the glass panel over photos in both appearances with Reduce Transparency and Increase Contrast; VoiceOver speaking "Export complete" and the detail as the sheet closes; hover pausing the 6-second close; Show in Finder from the Store (sandboxed) build after the sheet released folder access; the sheet shrinking live from setup to progress to a problem result on macOS 14, 15 and 26.
- [ ] **Glass progress panels, live:** real Copy, Move, Metadata (XMP), Rename, Organize, Clean Up, Photos Open and Add to Album panels over bright and dark photos with Reduce Transparency and Increase Contrast; the opaque fallback on macOS 14 and 15; VoiceOver landing on Stop Copying… and announcing each step once; Full Keyboard Access Tab and Space to the ✕; the window lock against real clicks in the Info inspector and toolbar; Escape cancelling inline folder and routing checks; the "Reading Photos selection…" row in the chooser; Arabic layout live.
- [ ] **Rename/Organize result panel, live:** glass and Reduce Transparency in both appearances; VoiceOver announcing once after the sheet closes; ⌘Z and Undo from the panel during and after the refresh; the panel closing by itself 6 seconds after the refresh.

### Hardware and environments

- [ ] **Physical storage.** SD-card and exFAT reconnect of pinned archives;
  unplug during Copy/Organize; lid-close and power loss; network volumes; a slow
  destination for Export preflight and Copy Stop; removable/network media for
  Info EXIF reads; full-file recovery hashing on removable media
  (AUD-03, 06, 10, 14, 15, 18).
- [ ] **iCloud Desktop/Documents.** Live: open a folder made seconds earlier, mark
  during its upload, then Clean Up without a rescan. Still exact, so they can ask
  for a rescan or refuse the folder: scan ctime in Copy/Move/Rename/Organize, and
  folder creation dates in pins and `DirectoryBinding`.
- [ ] **Open selected files, live.** Finder's Open With and Services on several
  Desktop photos, a drop on the Dock icon, and the folder question in the signed
  App Store build.
- [ ] **Sustained installed-app runs.** A large RAW folder (the October RawCamera
  stall/crash did not reproduce in 3,328 test operations), a long session for live
  thumbnail pruning, and battery vs AC energy (AUD-09, 29).
- [ ] **Physical input and display.** Trackpad diagonal/momentum and touch, Dock
  dragging at cold launch and with an open folder, rename-row and Welcome edge
  dragging, physical frame pacing, SD-card preview softness, composited glass and
  the two-display transition (AUD-28).
- [ ] **Keyboards and assistive technology.** Custom shortcuts in a real shoot;
  ISO/JIS/dead-key/IME input; VoiceOver walkthroughs of the Folders outline and
  the lazy Export routing list.
- [ ] **File-tool sheets.** VoiceOver walkthrough of Export XMP retry and Rename/Organize/Export progress and results in LTR and RTL.
- [ ] **Compatibility.** Runtime on older macOS (14, 15, 26); RAW 9 on older or
  unsupported Macs, missing resources, failed downloads and compressed Fuji RAFs;
  the signed Store sandbox with stale/revoked grants and card reconnect (AUD-03).
- [ ] **Photos organization runtime.** Multi-batch, cancellation, revocation and
  process death on a real library, only with Alex's approval for library changes.
- [ ] **RAW corpus.** A licensed multi-camera RAW/JPEG/profile corpus with
  reference renders and sustained GPU/helper memory (AUD-19).

### People and accounts

- [ ] Back up the private Sparkle signing key and restore-test it.
- [ ] Clean install and real culling workflow with a tester.
- [ ] Code review by a collaborator.
- [ ] The designer's final shared app/site brand asset.
- [ ] External-editor XMP in Bridge, Lightroom Classic and darktable; separate
  RAW/JPEG conflict/reload in Capture One. Packet/resolver tests pass.
- [ ] Adobe Trust Center bulletins since October 2026; the page refuses automated
  access (AUD-20).
- [ ] Website dependency review. Owner: the website repository's release work (AUD-20).

### Distribution

- [ ] **TestFlight is out of scope (Alex, 4 November 2026).** Every delivery shows
  ITMS-90889: the bundle has no provisioning profile. Enabling TestFlight needs a
  Mac App Store provisioning profile for `com.alexandermarkin.louppe` (team
  P6F95J4ZPA) embedded as `Contents/embedded.provisionprofile` before signing,
  `com.apple.application-identifier` and `com.apple.developer.team-identifier`
  entitlements matching it, and `package_app_store.sh`/`verify_release.sh`
  changes to accept exactly that profile (they refuse unexpected profiles today).
- [ ] **Store upload of the default-backend resource bundle.** Its plist now carries
  `DT*` and `CFBundleSupportedPlatforms` keys from SwiftPM; only a real Store
  upload proves App Store validation accepts them.

## Later and research

These are deferred ideas. None starts without Alex's yes.

- [ ] **Idea: mark before a large archive finishes checking.** Alex on 22 December:
  not now, keep it as an idea to develop. Buffered Yes/No and Undo for one
  validated scope, saved at Ready through the normal root save. To solve first:
  a crash before that first save loses the early decisions (a small local journal
  could keep them), and leaving with unsaved decisions needs new “Decisions
  waiting to save” and discard choices.
- [ ] **Idea: opening and Ready in the same view containers.** Alex on 22 December:
  not now, keep it as an idea. Ready would update the opening's Folders pane, Info
  and grid in place instead of rebuilding them. It could remove at most the
  216–218 ms in “Warm-open stall at Ready”, is a large refactor of the opening
  views, and reusing only the grid's cell hosts made the swap 60 ms slower.
- [ ] **Archive gateway, from Alex on 25 October 2026.** Make Louppe a familiar front
  door to existing media, with culling as one activity. Product ideas below are
  deferred.
  - **Offline browsing.** Retain budgeted thumbnails/metadata for disconnected
    archives, clearly distinguish unavailable originals, and identify the drive
    needed for full detail or export. Open a disconnected pin read-only from the
    cache with a "Connect <drive>" banner, and give pinned archives their own
    thumbnail budget.
  - **Navigation through time.** Move from years to months to shoots to images;
    retain folder navigation and stable browsing anchors.
  - **Search across archives.** Query the metadata index of every pin, including
    disconnected ones (date range, camera, lens, film simulation, rating,
    decision, filename), and name the drive holding each result. Builds on the
    arbitrary metadata filters below.
  - **Backup coverage check.** Read-only: list items on a card or drive that are
    missing from a chosen archive, matched by identity or size plus EXIF. Pairs
    with SD-card ingest below.
  - **Archive health report.** Read-only: RAWs without their companion, orphaned
    XMP sidecars, zero-byte or unreadable files, and shoots duplicated across
    folders.
  - **Return to meaningful places.** Saved searches and shoot shortcuts extend
    the remembered browsing positions included in the archive foundation.
  - **Collections across folders.** Gather media for prints, portfolios or other
    projects without moving or duplicating originals.
  - **Rediscovery.** Explore older favorites, overlooked shoots and unreviewed
    media using existing dates/decisions first; semantic search is later research.
  - **Editor and file handoffs.** Make revealing originals, opening an editor and
    exporting a rediscovered selection straightforward; reuse existing actions.
- [ ] **Automatic blur detection.** Experiment with measured relative softness
  within bursts and verified detail crops. Flag uncertainty for human review,
  including low-texture and intentional-blur cases. Early-user feedback,
  11 October 2026; the 1.12 review explicitly deferred this research.
- [ ] **Additional media formats.** Identify a specific unsupported format and
  representative licensed fixtures before expanding support where macOS allows.
  JPEG XL, AVIF, and WebP decode routes already have regression fixtures.
- [ ] **Additional rename recipes.** Obtain Alex's desired ExifRenamer filename
  pattern before adding recipe controls. Keep exact previews, family/collision
  checks, and journaled undo.
- [ ] Portable recovery beyond the same relative filename: copied-and-renamed
  or reorganized copies need explicit remapping/verified content discovery.
  Physical originals already follow unique disk identity. Design recovery-history
  retention limits without losing unresolved decisions or the saved generation.
- [ ] **Older stars can win after a new export.** A photo has stars in both a folder
  and its subfolder's own session, and is then exported again. Opening the parent
  first carries its older stars, and the subfolder's newer ones don't return.
  Found by review, 1 January 2027; not reproduced.
- [ ] SD-card ingest, naming templates, and review during copy.
- [ ] Preview-first EXIF routing/auto-culling; never silently move originals.
- [ ] Arbitrary metadata filters beyond Fuji film simulation. Design supported
  tag discovery, typed value matching and bounded indexing; avoid repeated
  per-file reads when changing filters. Aymeric feedback, 20 October 2026.
- [ ] Detail/edge inspection beyond focus peaking (P, 1.15).
- [ ] Inline burst comparison with matched crops/synchronized zoom in the existing
  Gallery/Info surfaces; avoid new screens or user-facing modes by default.
- [ ] Scrollable subject/detail inspection in Info: user-selected region first,
  then investigate local face/subject crops. Preserve revision and pixel mapping.
- [ ] Video/audio Quality Cues with timestamped evidence and seek-to-interval in
  existing Gallery. Report sampling/track/channel coverage; reuse bounded frame
  and PCM work. Collect audio overload evidence before waveform sanitization.
- [ ] ML/AI Quality Cues research, 12 October 2026. Evaluate local pairwise
  preferences, Vision feature/face/aesthetics evidence, and optional OpenAI
  finalist comparison. Recheck models/pricing/privacy and validate usefulness;
  no models, cloud/API calls, uploads or automatic ratings in the first prototype.
- [ ] Scenes / chronological-story review.
- [ ] Embedded metadata in exported JPEG copies only, with a separate safety design.
- [ ] **Smaller interface ideas from the 19 November review.** Customize Toolbar;
  system symbol transitions on single icons; native drag-to-reorder in Rename and
  Organize on macOS 27, with locked levels in their own non-reorderable group.
- [ ] **Interface ideas from Alex's review on 4 November 2026.**
  - **Decision filter counts.** Show All/Undecided/Yes/No totals with the
    segmented control. Segments are equal width, so counts inside labels overflow
    the 340-point Filter panel at large totals; a row aligned under the segments
    fits Hindi but must follow NSSegmentedControl's app-level RTL mirroring.
  - **Optional neutral-grey photo surround in light mode.** Reduces glare when
    judging exposure. Reopens the decision below to keep one neutral photo
    background; decide that first.
- [ ] **Apple Photos file names:** Info shows a file's own name (`IMG_4107.HEIC`), while Grid and search know it as “Photo 1”. Find out what reading the names of a whole library costs, then use them in both.

## Decisions already made

- Keep one neutral photo background; custom backgrounds are not planned.
- XMP export supports Capture One. Further integration needs a separate proposal.
- Grid keeps bottom-aligned media on the filename, contact-sheet style (Alex,
  9 November 2026). Overlays and hit tests follow the fitted media frame, not
  the square slot.
- No stars or color under the thumbnail: photos rest on their filenames.
- A photo's date is the clock time written in its file, not moved to the Mac's
  time zone (Alex, 29 December 2026).
- Pins on network shares keep mounting when opened; `.withoutMounting` would make
  an unmounted share read as unavailable (Alex, 22 December 2026).
- No incremental reconnect on exFAT. A matching directory date doesn't prove
  unchanged membership across a remount, so the full scan stays.
- Left as measured on 22 December 2026 (AUD-06): Undo of a decision on 100k pairs
  takes about 145 ms, pausing a 200k-file proof pass about 44 ms, and a folder
  transition restarts background work of the outgoing session for one turn.
- No toolbar overflow priorities and no Export check animation (21 December 2026).

## Release procedure

Reuse these steps for each
version (see [UPDATES.md](Docs/UPDATES.md), [APP_STORE.md](Docs/APP_STORE.md) and
the [1.13.1 record](Docs/Archive/2026-11-04/RELEASE_1.13.1_PREPARATION_2026-11-04.md)). A new Store
submission replaces one still in review, so coordinate with the App Store session.

1. Bump `VERSION` once, finalize `## <version> (<build>) — <date>`, push
   fast-forward to `origin` and wait for green CI.
2. Run the full suite, the window-raising suites (idle ≥ 300 s), the four install
   gates and `Tests/run_performance_checks.sh` on that commit. Bring `verify-louppe` up to date
   with pstack's `maintain-verification-skill` pass (read it from
   `cursor/plugins/pstack/skills/`).
3. After `source Scripts/lib/xcode_env.sh` and
   `export LOUPPE_SCRATCH_PATH="$LOUPPE_RELEASE_SCRATCH_PATH"` (the Mac's default
   toolchain is the Command Line Tools, which can't build SwiftUI macros):
   `./build_app.sh --developer-id 'Developer ID Application: SAMO DANNI EOOD (P6F95J4ZPA)'`,
   `./Scripts/notarize_release.sh --keychain-profile louppe-notary`,
   `./Scripts/prepare_update_feed.sh`, `./Scripts/verify_release.sh --publishing`.
   The release scratch is in `/private/tmp` (cleared at restart), so run these
   commands in one session.
   Keep the app, ZIP, notarization files and feed in
   `dist/release-preparation/<version>-<build>-<date>/direct/`.
4. `git tag -a v<version> <commit>`, push the tag, `gh release create v<version>
   <Louppe.zip> <Louppe-update.zip> --title "Louppe v<version>" --notes-file <notes> --verify-tag --latest`,
   then commit and push `appcast.xml` at the repository root. The Homebrew workflow retries its push if
   the feed commit lands first; rerun it only if all five attempts fail. Check the
   public ZIP hash, feed bytes, both Sparkle signatures, latest-download and the
   six website pages.
5. Idle-gated, upgrade an isolated copy of the previous public archive with the
   retained headless Sparkle driver (`headless-update.swift`, `run-idle-checks.sh`
   in the newest release-preparation folder's `sparkle-check/`; update the paths),
   linked to the previous archive's Sparkle and signed with the Developer ID
   identity, outside iCloud, and compare `Contents/`.
6. Replace `/Applications/Louppe.app` with the released archive after the install
   gates; quit Louppe by PID only if it is running; preserve preferences.
7. In a new shell, so the direct build's scratch path isn't shared, and in a
   detached checkout of the tag: `./build_app.sh --app-store`,
   `./Scripts/verify_release.sh --app-store`, `./Scripts/package_app_store.sh
   --application-identity 'Apple Distribution: SAMO DANNI EOOD (P6F95J4ZPA)'
   --installer-identity '3rd Party Mac Developer Installer: SAMO DANNI EOOD (P6F95J4ZPA)'`.
   Hand the pkg path, SHA-256, size and commit to the App Store session; Alex
   clicks Deliver in Transporter.
8. Write `Docs/Archive/<date>/RELEASE_<version>_PREPARATION_<date>.md` and update this backlog.
