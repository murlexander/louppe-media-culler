# Louppe app backlog

Updated on 8 December 2026. **1.15.0 (20) is published** on GitHub, Sparkle and
Homebrew (8 December; [release record](Docs/Archive/2026-12-08/RELEASE_1.15.0_PREPARATION_2026-12-08.md)).
It is also live on the App Store.
Implemented changes belong in [CHANGELOG.md](CHANGELOG.md); this backlog
contains unfinished work only.

[Release procedure](#release-procedure) ·
[Manual acceptance](#manual-acceptance-needs-hardware-or-alex) ·
[Agent work](#agent-work) · [Later and research](#later-and-research)

[App guide](Docs/DEVELOPMENT.md) · [Website backlog](https://github.com/murlexander/louppe-website/blob/main/BACKLOG.md) ·
[1.15.0 release record](Docs/Archive/2026-12-08/RELEASE_1.15.0_PREPARATION_2026-12-08.md) ·
[1.14.1 release record](Docs/Archive/2026-11-17/RELEASE_1.14.1_PREPARATION_2026-11-17.md) ·
[1.14.0 release record](Docs/Archive/2026-11-13/RELEASE_1.14.0_PREPARATION_2026-11-13.md) ·
[1.13.1 release record](Docs/Archive/2026-11-04/RELEASE_1.13.1_PREPARATION_2026-11-04.md) ·
[1.13 release record](Docs/Archive/2026-11-04/RELEASE_1.13_PREPARATION_2026-11-04.md) ·
[1.13 backlog record](Docs/Archive/2026-11-04/BACKLOG_1.13_2026-11-04.md)

Keep audit IDs stable and each task in one list. Check current code and reproduce
suspected bugs before changing behavior. Implementation alone does not close
manual acceptance. Completed outcomes stay in version history and dated reports.
Research notes, publicity plans, and CAS notes stay in Obsidian.

Closed in 1.13, with evidence in the dated records: large-folder opening, pinned
archives, Photos album organization and archive folder navigation (agent work);
AUD-05, 09, 10, 11, 12, 13, 14, 15, 17 and 21; and the agent-runnable parts of
AUD-03, 18, 19, 20, 28 and 29. Their remaining hardware and people checks are
listed once under Manual acceptance.

## Release procedure

The 1.13 and 1.13.1 releases followed these steps; reuse them for the next
version (see [UPDATES.md](Docs/UPDATES.md), [APP_STORE.md](Docs/APP_STORE.md) and
the [1.13.1 record](Docs/Archive/2026-11-04/RELEASE_1.13.1_PREPARATION_2026-11-04.md)). A new Store
submission replaces one still in review, so coordinate with the App Store session.

1. Bump `VERSION` once, finalize `## <version> (<build>) — <date>`, push
   fast-forward to `origin` (never the `murlexander` remote) and wait for green CI.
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
   then commit and push `appcast.xml`. The Homebrew workflow retries its push if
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
- [ ] **louppe.eu privacy page:** the map text is on website branch `site-1.16`; publish it before this ships.

### 1.16 checks

- [ ] **Usage counts end to end:** a release build (direct and signed Store) sends each of the six counts once to the deployed Worker, and Don’t Share sends nothing. Owner: agent with the Worker deployed.
- [ ] **Store signing:** `package_app_store.sh` accepts the six entitlements, including outgoing network and USB, with the real identities.
- [ ] **VoiceOver reading order:** the Welcome usage-counts section (heading, question with its What’s sent link, then Share and Don’t Share), the Settings switch, and Alex's support letter (heading, text, then its buttons; Return presses none).

- [ ] **Share, live:** an AirDrop that arrives, Export's sheet closing after it, and the share menu in the signed App Store build.
- [ ] **Arabic leftovers:** the Filter and Sort popovers were fixed and checked in the installed app (22 December). Segmented controls such as Filter's Decision row still keep left-to-right order, and the Review tips popover got the same fix but wasn't opened live.

### 1.15 checks

- [ ] **VoiceOver:** opening and Ready tile names, reading order and actions after scrolling; Undo after a partly failed Rename or Organize; Sort/Filter headings and focus while warning remedies stack.
- [ ] **macOS 14:** toolbar popovers, the Range/Year/Date chooser, adaptive sheet actions, inactive thumbnail selection and accessibility fallbacks.
- [ ] **Window activity and accessibility:** selection outlines while switching real windows with Increase Contrast and Differentiate Without Color, over bright and dark media.
- [ ] **Camera in the Store build:** the installed direct build opened an X-T50 on 27 December (started from T3 Code, so with its permission; the prompt on a normal launch was not checked). Still to do: open a camera, export and clean up with the build signed for the Store. A sandboxed test app with these six entitlements found and read an X-T50. Not tried in the sandbox: fetching a whole file (`download`), which only cameras without partial reads need. Owner: agent with the signing identities.
- [ ] **Recent folders and pins, live:** a drive that sleeps, is ejected and comes back while the start screen shows.
- [ ] **Culling on other cameras:** Canon, Nikon and Sony over PTP, one that refuses partial reads, a camera with two cards, a card with video folders, and clips, also over 4 GB. Checked only with a Fujifilm X-T50.
- [ ] **Deleting on other cameras:** whether a RAW stays when its JPEG is deleted, on Canon, Nikon and Sony. An X-T50 keeps it (26 December 2026). Louppe checks this on each camera and keeps a copy until then (`CameraFolder.partners`).
- [ ] **Nikon clips over 4 GB by cable:** Nikon has its own 64-bit size (0x9421) and read (0x9431) commands, through `requestSendPTPCommand`. Until then such clips don't open. Needs a Nikon.
- [ ] **Cards and folder switching:** Rename/Organize, Undo and interrupted recovery on an exFAT card; quick Finder, Dock and pinned-folder switching in the signed sandboxed build.
- [ ] **Displays and playback:** Retina/non-Retina display changes, resizing and full screen while photos decode; video full screen and Picture in Picture.

- [ ] **Photos portrait playback:** verify full top/bottom bars while playing and resizing portrait/rotated originals; live light/dark captures verify the paused first-frame fit.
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
- [ ] **Rename/Organize result panel, live:** glass and Reduce Transparency in both appearances; VoiceOver announcing once after the sheet closes; ⌘Z and Undo from the panel during and after the refresh; the panel staying until Close.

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

## Agent work

Optimized whole-job XMP measurements put ordinary Copy, Move and publication
jobs within 0.69–1.17× of 1.14.0, so the census redesign below waits. The 1.15
checks above remain unverified for 1.15.0.

- [ ] **1.16: finish the usage-counts release (Alex approved adding them to 1.16 on 22 December; the release itself needs his yes).** The app side is on `main`. The website side (privacy page in six languages, the `app_counts` collector, `workers/louppe-counts`) is in website branch `site-1.16`, which also holds the text for the iPhone and iPad counts. The Worker and D1 database at `louppe-counts.alex-markin.com` are live with all six counts; the read token is in Keychain `louppe-counts`/`read-token`, and the Worker keeps only its SHA-256. At release: publish `site-1.16` before the app, so “What’s sent” opens the finished privacy page; run the update-feed preparation and `Scripts/verify_release.sh --publishing`; update the `louppe-stats` skill (add app counts; `Louppe.zip` counts installs, `Louppe-update.zip` counts Sparkle updates); in App Store Connect, set the privacy answers to Product Interaction, Analytics, not linked, no tracking, and add a review note about the counts and `network.client`; then remove the worktree `~/.louppe-worktrees/funnel-website`, which `site-1.16` replaced. Optional with the next Worker deploy: rate-limit IPv6 callers by /64 prefix, not by single address.
- [ ] **Louppe for iPhone and iPad: finish its App Store release (Alex approved preparing it 26 December; upload and submission each need his yes).** The app is called Louppe, not Louppe Pocket. Its iOS 1.0 draft is in this app's App Store Connect record with text in 11 languages and review notes. Build 222 is in TestFlight since 28 December, and its privacy text is live on louppe.eu. Open: the final build, screenshots in the draft, and a real tip on a device. Steps: `Store/README.md` in `~/Documents/code/Codex/2026-12-23-louppe-pocket`.
- [ ] **1.16 also carries the speed work, culling from a camera and Alex's support letter (Alex approved 26 December).** All three are in the 1.16.0 changelog entry; correct its date at release. The Store text with them is in `Docs/app-store-1.16/metadata.json`, the louppe.eu text on website branch `site-1.16`. Drop the letter's line about the iPhone and iPad app in the first Mac release after that app is out.
- [ ] **1.16: the map view ships in it (Alex approved 24 December).** The packages prepared on 22 December have the same version and build number but lack the map, the speed work and cameras. They are in `dist/release-preparation/1.16.0-21-2026-12-22-OUTDATED-do-not-publish`: rebuild, sign, and notarize from `main`, and correct the changelog date. The website for 1.16 is branch `site-1.16` (worktree `~/.push-worktrees/louppe-site-116`): merge website `main` into it just before publishing, set the privacy date, and go through “Louppe 1.16 copy” in its `BACKLOG.md`. The Store text is only in `Docs/app-store-1.16/metadata.json` and the review notes in `Docs/APP_STORE_LISTING.md` and `Docs/APP_STORE.md`; the signed-build checks for the map are in `~/Documents/code/Codex/2026-12-23-bold-push/louppe-growth/release-1.16-map.md`, whose listing text is out of date. Polish, Korean, Italian, and Dutch Store pages go out with 1.16 (Alex approved 24 December); the US name test waits for the version after it.
- [ ] **1.16 in App Store Connect: the draft exists (Alex approved 26 December).** Use the 1.16.0 draft instead of creating a version. It has no build, its release type is manual, both new age rating questions are answered No, and Graphics & Design is the second category. The age rating answers are due 15 January 2027, and a featuring nomination went to Apple with 14 January as the date; if the release moves, change the nomination's date. Still to do:
  - **Text and build (read 28 December):** the 11 locales still hold the 1.15 text, and Polish, Korean, Italian and Dutch are not in the draft. Fill all 15 from `Docs/app-store-1.16/metadata.json` when the build is there. No 1.16 build was ever uploaded, so build number 21 is free.
  - **Accessibility labels:** declare Dark Interface, Differentiate Without Color Alone and Reduced Motion for Mac, and publish them with 1.16. Leave out VoiceOver, Voice Control, Sufficient Contrast, Captions and Audio Descriptions until someone tests them.
  - **Preview video:** filmed from `e82941d6` and uploaded to the draft's en-US page on 26 December: `media-library/2026-12-26-store-preview/exports/en-US/louppe-preview.mp4`. Its poster is the map frame (16.5 s). Apple finished processing it, and the draft holds the poster time (checked 28 December). Film again if the toolbar, Gallery, Grid, Map, Filter or Export changes before 1.16 ships.
- [ ] **Store first screenshot for 1.16 (Alex approved the design 8 December): uploaded to the draft 26 December, goes live with 1.16.** Recaptured in the active window on 26 December from `e82941d6`, with the Map button and without faces, in all 11 locales: `media-library/2026-12-26-store-preview/exports/<locale>/01-ratings.jpg`. Replace only scene 1, keep the subtitle “Rate & sort RAW, JPEG, video”, and recapture if the Grid or toolbar changes before 1.16 ships. The captions outside English have had no native review.
- [ ] **Candidates after 1.15.0: consistency review leftovers (don't start without Alex's yes).** From the 19 November review (Opus + Fable, artifact `WHYu4ekaQePsAfMgg53Cc9`): the folder as the native window title with counts as its subtitle (F15; the prototype in `~/.louppe-worktrees/consistency-ae` needs rework); Customize Toolbar (O13); system symbol transitions on single icons (O15/F16); native drag-to-reorder in Rename and Organize on macOS 27, with locked levels in their own non-reorderable group (O11). The video corner capsule and Welcome's size observer are on `main`. Dropped after the 21 December review: toolbar priorities and the Export check animation.
- [x] **Name skipped files too (Alex approved on 22 December, for after 1.16).** The notice that names a left-out folder also names photo, video and audio files whose names macOS can't read, and any file whose extension it can't read. Text files with such names are still skipped with no notice.
- [ ] **After 1.16: read the time zone offset from Nikon RAW (Alex approved 26 December).** Info says “No UTC offset; assumed Europe/Madrid” for `DSC_5836.NEF` (Z 6II), but exiftool finds `OffsetTime` +03:00 in its ExifIFD. An X-T50 RAF does the same while its JPEG shows UTC+01:00 (27 December, opened from the camera). ImageIO returns no offset keys for the file, so `MetadataExtractor.captureDateEvidence` falls back to the Mac's own zone. Read the offset from the file when ImageIO omits it. First check which other cameras and RAW types this affects, and what the wrong zone changes besides Info.
- [ ] **Archive work, next.**
  - Design: [folder-first brief](Docs/Archive/2026-12-15/ARCHIVE_FOLDER_FIRST_2026-12-15.md).
  - [x] **Read-only folder navigation during opening.** Opening shows the
    remembered folder (verified by directory identity) read-only until Ready;
    cold exFAT first-folder pixels 4.0 s → 0.7 s pinned, 11.9 s → 5.8 s with an
    empty index ([numbers](Docs/PERFORMANCE.md#main-actor-rule)).
    Choosing another folder before Ready is not offered.
  - [ ] **Verify** the remembered-folder opening on the real exFAT archive
    (read-only) and live in light and dark, and VoiceOver on its disabled
    "All Media › folder" row (the chevron is hidden; the row isn't checked),
    on the Folders pane's path (read as one value), and on the toolbar status
    (both lines once, no announcements while the count changes).
  - [ ] **Warm-open stall at Ready.** A warm, pinned open of 16,848 JPEGs
    on FSKit exFAT blocks the main thread 250–257 ms at Ready (it was 286–305
    ms; an APFS copy matched the earlier figure), in a remembered folder or
    All Media. `mainPublication`
    is now 29–34 ms. The handoff checks only the handed-off files, and L10n
    caches validated templates. The rest, 216–218 ms (`readyViewSwap`), is
    SwiftUI building and laying out Ready's tree. Blanking one subtree at a
    time took about 105 ms off for Grid (27 new cells), 90 ms for the
    Folders pane, 40 ms for Info and left 54 ms for the toolbar and the rest.
    No single view costs enough for a small fix, and reusing the opening
    grid's cell hosts made the swap 60 ms slower.
  - **Incremental reconnect: not planned for exFAT.** A matching directory
    mtime doesn't prove unchanged membership across a remount (2-second
    resolution, ancestors unchanged, no FSKit guarantee); keep the full scan.

- [x] **Photos staging cleanup:** yield bounded, freshly journal-checked chunks to pending file-command workers; retain recovery sources and retry markers.
- [x] **Grid follow after filtering:** pointer decisions preserve browsing position without suppressing the next keyboard follow.
- [x] **Opening modifier selection:** implicit current, range anchors and Command toggles match Ready through physical-file handoff.
- [ ] **Later, XMP job cost:** census visits grow with families × folder size (4k flat-folder Move ≈ 6.4 min, as in 1.14.0). Whole-job runner: `Tests/run_xmp_job_cost.sh`. Candidate design: one census per directory per batch with a kqueue change proof on the verified descriptor and a full re-census on any event; local APFS/HFS only. Ship only with a confirmed ≥20% 4k flat-folder gain, keeping fresh descriptor-bound checks and the between-family regression.
- [x] **Follow-up, suite isolation:** await visible Grid thumbnail pixels even after shared-cache eviction; isolate view preferences and close the host. Match the collection’s nonconcurrent document and await isolated native wheel bounds changes before mixed gestures. Keep viewport, media-read and timing assertions.
- [x] **Follow-up, connected-drive accessibility harness:** the hosted rows' labels, capacity (including "Capacity unavailable") and Choose press are checked offscreen through SwiftUI's accessibility tree, one button per drive, each choosing its own folder.

- [x] **Alternate-track analysis:** language alternatives in one audible group measure the enabled default track; Info's meters and Gallery's waveform show it only while the player plays that default option.
- [ ] **Verify** stereo/APAC fallback analysis with a real iPhone spatial recording; sandboxed Copy from a granted external-drive subfolder; XMP planning on a volume with unknown case sensitivity.
- [x] **Bound and drain** native video-header reads: timeout and scan cancellation call `cancelLoading()`, the asset is released off the scan workers, and at most four abandoned reads stay counted before new reads report unavailable.
- [ ] **Pins on an absent server, what's left.** Another pin's slow bookmark no longer delays an opening. The pin list shows at launch without waiting for it. A real dead server isn't measured, and while one pin doesn't answer, a change to another (its drive connected, for example) shows only when that pin is opened. Alex said no on 22 December to resolving with `.withoutMounting`: an unmounted share would then read as unavailable and a click would ask to locate it.
- [x] **Header-read follow-ups (review, 15 December 2026), closed on 22 December without changes.**
  - A process-wide limit on header reads would matter only for overlapping scans of a volume that hangs, and could make a healthy scan wait.
  - The Photos original lane holds one thread for at most about 16 s. Moving it off the detached task would lose that task's cancellation.
  - Language alternatives that differ only by region (`pt-BR`/`pt-PT`) or share a language (commentary) are rare and shown as unavailable. A guess could measure the wrong track.
  - A media file whose scan couldn't read it has no length in Grid's badge or in sorting until a rescan. Failed reads aren't cached, so ⌘R tries again, and Gallery uses the player's length.
- [ ] **1.15 follow-ups from the 1.14.0 release (13 November 2026).**
  - [x] Prevent hardened-runtime signature false failures from early-exit pipes; fixtures retain unsigned, wrong-team and missing-runtime rejection.
  - [x] Check native Filter search focus-ring coloring: retain the system keyboard-focus indicator. The macOS 27.2 SDK has no per-field color setter; suppressing/replacing the ring would lose native focus behavior.
- [ ] **Follow-ups from the 1.15.0 release (8 December 2026).**
  - `verify-louppe`: add an Apple Photos feature file (opening a selection and
    Add to Album on the progress panel; tier B only) and run the live pass of
    the maintenance procedure, which needs Louppe closed or a handover.
- [x] **AUD-06: remaining projection costs.** At 100k (optimized), filter
  toggles take ≤ 28 ms, Name → date 12 ms, search apply 20 ms, grouped restore
  under camera, file type or subfolder 5–13 ms, the first Subfolder sort
  21–38 ms, a decision-only predicate 8 ms, and Select All → decision on 100k RAW+JPEG pairs ~100 ms whether or not the
  proof queue is running. Reviewed on 22 December and left as they are:
  - Undo of that batch takes about 145 ms (×1.15 the decision). Two small changes,
    reusing a pair's index and reading only decisions, gave 144.9 → 143.6 ms
    (median of 7 interleaved runs each, 141.7–158.0 and 132.3–145.2), far below the
    20% needed to land; Undo of 1 or 50 items stayed under 0.1 ms. Fusing the reads
    into the decision writes under one lock is untried.
  - Pausing a 200k-file proof pass releases its admitted file list on the main
    actor when the pass ends (~44 ms), too short to notice on one click.
  - Folder transitions (`openFolder`, `rescan` and about six more) clear
    `isSessionTransitioning` before `beginOpeningFolder`, so the outgoing
    session restarts prefetch, quality cues and its proof pass for one turn.
    That is wasted background work with no wait for the user, and the fix
    would reorder all of those paths.
- [ ] **Agent tooling follow-ups (audit of 20 agent threads, 9 November 2026).**
  The entry-point scripts landed; these remain, highest value first.
  - A guarded installed-app smoke driver (screen lock, frontmost app and point
    ownership checked before every event) for folder click focus, view switching
    and playback; runs only when Alex hands over the desktop.

## Later and research

These are deferred ideas, not committed implementation scope for 1.13.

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
  deferred; large-folder performance and remembered/pinned archives shipped in 1.13.
  - **Offline browsing.** Retain budgeted thumbnails/metadata for disconnected
    archives, clearly distinguish unavailable originals, and identify the drive
    needed for full detail or export. Open a disconnected pin read-only from the
    cache with a "Connect <drive>" banner, and give pinned archives their own
    cache budget: the metadata index (32 folders, 40,000 entries per snapshot)
    is too small for one large archive, and other folders can evict it.
  - **Navigation through time.** Move from years to months to shoots to images;
    retain folder navigation and stable browsing anchors. The scrubber and Jump
    to Date are planned under Agent work; shoots remain here.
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
- [ ] **Embedded shoot map.** Consider only after demand justifies the interface
  and resource costs; the explicit Open in Maps action is planned under Agent work.
- [ ] Portable recovery beyond the same relative filename: copied-and-renamed
  or reorganized copies need explicit remapping/verified content discovery.
  Physical originals already follow unique disk identity. Design recovery-history
  retention limits without losing unresolved decisions or the saved generation.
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
- [ ] iPad Grid companion.
- [ ] Embedded metadata in exported JPEG copies only, with a separate safety design.
- [ ] **UI review follow-ups after 1.13, from Alex on 4 November 2026.** From the
  blind screenshot review of the 1.13 UI polish; not for 1.13.
  - **Decision filter counts.** Show All/Undecided/Yes/No totals with the
    segmented control. Segments are equal width, so counts inside labels overflow
    the 340-point Filter panel at large totals; a row aligned under the segments
    fits Hindi but must follow NSSegmentedControl's app-level RTL mirroring.
  - **Optional neutral-grey photo surround in light mode.** Reduces glare when
    judging exposure. Reopens the decision below to keep one neutral photo
    background; decide that first.
  - **Rejected:** stars and color under the thumbnail. It conflicts with the
    contact-sheet Grid rows, where photos rest on their filenames.

## Decisions already made

- Keep one neutral photo background; custom backgrounds are not planned.
- XMP export supports Capture One. Further integration needs a separate proposal.
- Grid keeps bottom-aligned media on the filename, contact-sheet style (Alex,
  9 November 2026). Overlays and hit tests follow the fitted media frame, not
  the square slot.
