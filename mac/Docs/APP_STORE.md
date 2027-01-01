# Mac App Store submission

Louppe builds two products:

- `./build_app.sh`: direct download with Sparkle and a release ZIP.
- `./build_app.sh --app-store`: sandboxed Store app with a privacy manifest,
  no Sparkle or update feed. Its ZIP is for local checks, not upload.

Keep both distribution channels shipping each version. Publish the GitHub build
when its notarized archive and signed update feed are ready, without waiting for
Store approval. See [direct releases](UPDATES.md) for that handoff. Both builds
remain free; their update and tipping routes stay separate as described below.

Store updates come through Apple; the app cannot add code after review.
The app requests read/write file access only to selected folders. Recent folders
use security-scoped bookmarks. Export destinations retain access while a
recovery journal needs it; completing or retiring that record releases access.
Opening Apple Photos requests Photos library permission. The Photos entitlement
and usage description are required; review never issues library change requests.
The outgoing-network entitlement (`com.apple.security.network.client`) exists
for the anonymous usage counts below and for Apple's map in the map view, which
MapKit loads inside the app's sandbox. MapKit needs no entitlement of its own on
macOS: `com.apple.developer.maps` is for routing apps. Apple Photos' iCloud downloads go
through PhotoKit and need no entitlement of Louppe's own.
Edit the prompt in `Packaging/InfoPlist/*.lproj`; English fills Info.plist.
Optional iCloud downloads use PhotoKit after the person enables them. The app
requests no broad Pictures, Movies, Music, Full Disk Access, camera (as in taking
pictures), microphone, contacts, or accessibility permissions.

Opening a camera on a cable uses ImageCaptureCore, which inside the sandbox
needs `com.apple.security.device.usb` ([Apple](https://developer.apple.com/documentation/imagecapturecore)).
It is an ordinary sandbox entitlement: no provisioning profile, approval or
written justification. When a camera is connected, macOS asks once for access to
removable volumes, with `NSRemovableVolumesUsageDescription`. Louppe reads
the camera, and deletes from it only after the person confirms Clean Up. Nothing leaves the
Mac, so the App Privacy answers and the privacy manifest stay as they are. Name
the feature in the description and paste this into the review notes:

> New: review photos and videos on a camera connected by USB. Connect a camera
> set to PTP or MTP and switch it on. macOS asks for access to removable volumes;
> choose Allow. The camera appears on the start screen under “Cameras and drives”.
> Click it and its photos open like a folder, without being copied. Export copies
> chosen photos to a folder. Clean Up, after a confirmation, copies photos to the
> Trash and then deletes them from the camera, if the camera allows that. The
> com.apple.security.device.usb entitlement is used only for this, through Apple's
> ImageCaptureCore. Without a camera, everything else can be reviewed with the
> sample media.

Listing text, keywords, localizations, and search measurement: [APP_STORE_LISTING.md](APP_STORE_LISTING.md).

## Release-note copy

App Store release notes must not mention Revolut or the GitHub version, and must
not reuse the GitHub support-link introduction. Describe the Store app’s changes;
optional Apple in-app tips may be mentioned. The prepared 1.11 Store update copy
contains no Revolut or GitHub reference.

## Optional tips

The Store build adds **Louppe → Support Louppe…**. Tips use StoreKit 2
consumables; they are repeatable, grant no features, and never renew. The same
menu in the direct download opens `https://revolut.me/murlexander`, matching
the website's support link. Routing is fixed at compile time with `APP_STORE`;
the Store executable includes no Revolut route, and the direct executable
includes no StoreKit payment flow. Existing GitHub installations receive the
button when updated. Apple supplies localized prices and product names.

Before live testing or submission, create these **Consumable** products in
the existing App Store Connect record (prices are configured there):

| Product ID | Reference/display name | Base price (EUR) |
| --- | --- | --- |
| `com.alexandermarkin.louppe.tip.small` | Small Tip | €3 |
| `com.alexandermarkin.louppe.tip.medium` | Medium Tip | €7 |
| `com.alexandermarkin.louppe.tip.large` | Large Tip | €18 |

The iPhone and iPad app shares this record as a universal purchase and sells the
same three products (Alex approved 26 December 2026). It is an iOS 1.0 draft
there and must ship with the Mac app's bundle ID, `com.alexandermarkin.louppe`.
Name, subtitle, categories, age rating, privacy answers and tips are shared, so
a change to them changes both apps. iOS can be removed from the record until its
first build is uploaded. Its release plan is `ios/Store/README.md`.

Add localized names/descriptions, pricing, availability, and review screenshots.
Describe each as an optional one-time tip with no feature unlock. Complete the
Paid Apps agreement, tax, and banking requirements. Submit the first in-app
purchases with the app version. Enrollment in Apple's Small Business Program
is separate from implementing payments; it determines the applicable reduced
commission. Do not upload or alter the version already under review as part of
local implementation.

The transaction listener starts at app launch and finishes only verified,
non-revoked tip transactions, including unfinished purchases and later
approvals. Consumables have no restorable entitlement, so no Restore button is
needed. Empty catalogs and StoreKit errors offer retry without initiating a
payment; cancellation shows no success, and pending approval blocks another
tip in the current process until approval arrives.

Test a signed Store build with Apple's sandbox: localized prices, success,
cancel, failed/unverified payment, pending approval (including closing the tip
window and relaunching), repeat tips, and unavailable products. Local mock
tests cover presentation states and duplicate-click gating; they do not prove
Apple checkout, sandbox networking, receipt verification, or settlement.

## Rating requests

The Store build may request Apple's standard rating prompt once a finished job's
result panel closes (for Clean Up, once its progress closes). It waits for three
clean, nonempty finished jobs on two different days, counted across app
versions, and asks at most once per version. Jobs that count: Copy, Move,
Rename, Organize, Clean Up (not ⌘⌫ on the selection), Metadata (XMP) and Add to
Album. Failed, partial, stopped and empty jobs and restores never count, and
neither does a rename from Info's pencil. Two requests are at least 14 days
apart; a request from before 1.16 counts from the first 1.16 launch. Requests wait for an active app with no file operation, recovery, or
modal UI; Apple also controls whether the prompt appears. There is no
pre-prompt. The small UserDefaults counters stay on the Mac.

## Support letter and one ask per launch

A sheet on Welcome carries a short letter from Alex (`SupportLetterView`, rules
in `SupportLetterHistory`). It is chosen at launch and opens only on a quiet
Welcome: no result, error, job, sheet or open panel for a full second. It never
shares the window with a job's result. Opening a folder first leaves it for a
later launch, and a Finder open closes it.

A sorting day is a day with at least one Yes or No.

- **1.16 letter:** anyone who updated to 1.16.x, at the first quiet launch. It
  says what is new and that the iPhone and iPad app is coming, then asks for
  support. Update that line in the first Mac release after the mobile app is out.
- **First letter:** everyone else, after five sorting days and two weeks since
  the first of them.
- **Later letters:** five more sorting days and at least six weeks since the
  last one, with **Don’t Ask Again**.
- **End:** a Store tip (also one found in the purchase history on macOS 15 and
  later) or Don’t Ask Again ends it for good. The direct build can't see a
  Revolut payment, so opening that page from anywhere pauses it for a year.
- **Rating requests:** the letter keeps seven days away from the last one.

The Store button is **Leave a Tip…** (the StoreKit tip window). The direct
download has **Support Louppe** (Revolut) and, on the first letter, **Star on
GitHub**. Return presses no button, so it never opens a payment page; Escape
closes. The history is `louppe.supportLetter.history` and stays on the Mac.

At most one ask shows per app launch: the usage-counts choice on the start
screen, a rating request, or the letter. The usage-counts choice waits for a
launch with no letter due.

## Usage counts

Both builds can send six anonymous counts, each at most once per install, to
`https://louppe-counts.alex-markin.com/v1/count` (Alex's Cloudflare Worker):
`opted_in` when the person first chooses Share, `first_mark` for their first
Yes or No, `second_day` for a Yes or No on a later calendar day, 12 hours to
30 days after the first, `first_finish` for the first job that finished cleanly
(the jobs that count toward the rating request), `first_camera` for the first
photos opened from a camera or from a volume with a DCIM folder, and
`first_photos` for the first opened from Apple Photos. The list is final for
1.16: consent covers only the counts the question names, so a later addition
means asking everyone again. The iPhone and iPad app sends the same counts, except
`first_photos`, with the channel `ios`. Each request is
`{"event", "channel": "store"|"direct", "cohort": "<UTC ISO week>"|"existing"}`
and nothing else: no version, device, locale, folder, file or count. Nothing is
sent until the person chooses **Share** on the start screen or turns on
**Settings → Permissions → Share anonymous stats**; **Don’t Share** and turning the
switch off stop sending. Milestones are kept locally either way and go once
sharing is on. Debug and review builds, tests, captures and background launch
checks never send, and a background launch records nothing. Installs that were used before this version report the
cohort `existing`. A 2xx response marks an event sent; 400 and 405 end it; other
failures wait for the next launch, with no retry loop.

Review-notes paragraph (paste into App Store Connect):

> Until the person answers, Louppe's start screen asks whether to share six anonymous
> counts: that the person chose Share, their first Yes or No decision, a
> decision on a later day, their first finished job, and their first use of a
> camera or card and of Apple Photos. Both buttons are equal and the app works fully
> either way; Settings → Permissions → Share anonymous stats changes the choice.
> Each count is one HTTPS request to louppe-counts.alex-markin.com with only
> the event name, the distribution channel and the week (or “existing” for
> installs older than the counts); no identifier,
> version, file or photo data. The com.apple.security.network.client
> entitlement is also used by the map view, which shows Apple's map through MapKit
> after the person chooses Show Map. The map opens on the area where the photos were taken; Louppe sends no photos or file names. The choice can be withdrawn in Settings → Permissions. The rating request uses
> Apple's standard prompt with no pre-prompt.

## Build checks

`./Scripts/verify_release.sh --app-store` checks the loose app and archive
independently: sandbox, selected-folder read/write, bookmark, outgoing-network and
USB entitlements; valid `Packaging/PrivacyInfo.xcprivacy`; no Sparkle framework,
link, or feed key; matching version/build, Photography category, and both
third-party notices. `package_app_store.sh` accepts exactly six entitlements:
those five and Photos.

The manifest declares no tracking. Its one collected data type is Product
Interaction, not linked to the person, for Analytics: the usage counts above.
Its API reasons cover selected media and cache timestamps, capacity
display/write checks, elapsed timers, and app preferences; all stay on the Mac.

## Before packaging

1. Test the exact Store build on a physical Mac: select a media folder, scan,
   reopen Recent, save ratings, Copy, Move, Trash/Undo, Organize, video/audio
   playback, waveform analysis, and recovery after cancelling Copy. Card
   removal or revoked access must show an actionable error and preserve media.
2. Check **Help → Privacy Policy** and About’s privacy link. Create the
   `com.alexandermarkin.louppe` App Store Connect record with `VERSION`,
   support URL `https://louppe.eu/`, and privacy URL
   `https://louppe.eu/privacy/`. In App Privacy, declare Product Interaction,
   used for Analytics, not linked to identity and not used for tracking; no
   other data type. Set accurate age/category ratings and use media you own or
   have permission to show.
3. Explain **Choose Media Folder…** and supply sample media in review notes.
   Analysis is local. Only explicit Rename, Move, Organize, or Trash commands
   change original names or locations; XMP writes affect sidecars. In an Apple Photos
   review, Clean Up asks first and then moves the chosen items to Recently Deleted
   through PhotoKit, which shows its own confirmation. Mention optional
   video/audio features and the Command Palette, and paste the usage-counts
   review-notes paragraph above.
4. Install SAMO DANNI EOOD’s (P6F95J4ZPA) Apple Distribution or Mac App
   Distribution application identity and Mac Installer Distribution identity.
   Check `security find-identity -v`; its codesigning filter hides installers.
   Rebuild the Store app immediately before packaging. Current sandbox-only
   entitlements need no provisioning profile; unexpected profiles are refused.

## Sign and upload

After checks pass:

```sh
./Scripts/package_app_store.sh \
  --application-identity 'Apple Distribution: Your Name (TEAMID)' \
  --installer-identity '3rd Party Mac Developer Installer: Your Name (TEAMID)'
```

The script checks certificate classes/team before staging signing in
`/private/tmp`. It verifies app/package signatures and the complete expanded
payload, then publishes `dist/Louppe.pkg`. The checked app/ZIP stay intact;
failures preserve any previous package. It never uploads.

Installer verification requires a successful `pkgutil` signature check, the exact
selected certificate, and Apple's MacDistributionInstaller trust policy
(`1.2.840.113635.100.1.105`) with system trust. The human-readable status can
label a valid submission certificate “Development”; it is diagnostic text,
not the certificate-type gate. No Keychain trust overrides are needed.

Upload that package with Transporter and complete metadata, export
compliance, and review notes in App Store Connect. Never upload the
direct-download ZIP. Legacy
`3rd Party Mac Developer Application:` identities are also accepted; Developer
ID identities are refused. [Apple signing](https://developer.apple.com/documentation/xcode/creating-distribution-signed-code-for-the-mac)
and [packaging](https://developer.apple.com/documentation/xcode/packaging-mac-software-for-distribution)
describe these certificate requirements.

## Upload with Transporter

Delivery is one click by the owner; agents can't confirm Transporter's list
without taking the desktop. Hand over exactly this:

1. Open Transporter, choose **+** (Add Package), press ⌘⇧G and paste the
   package path.
2. Click **Deliver** once, then reply “delivered”.

Then check App Store Connect for the build. `open -g -a Transporter <pkg>` adds
nothing while Transporter has no window, so never report a package as queued
unless you saw it in the list. A second upload of the same build number fails
processing; the first delivery is unaffected.

## Screenshots

Store and website screenshots come from a committed SHA after UI work has
stopped (`git log <sha>..origin/main -- Sources/Louppe/Views` is empty), and
they must show the **active** window: colored traffic lights, accent-colored
selection, live Liquid Glass. Offscreen captures (`Scripts/capture_ui.sh`)
always render inactive, so they are for layout review only. Active captures need
the desktop: schedule them with the owner. Check every image's window chrome
before uploading.

New Store pictures and videos show no people's faces, in thumbnails and on the map
too. Look at every photo in the demo folder before filming, because Grid and the
Browser show all of them.

## App Store Connect facts

- A browser sign-in lasts about a day. Batch every App Store Connect task right
  after one, rather than spreading them over days.
- A screenshot stuck in processing (`UPLOAD_COMPLETE`) recovers when you delete
  it, upload it again and restore the order.
- The public lookup API and product page lag App Store Connect by up to a day;
  check review status in App Store Connect itself.
- Submitting a new build replaces one still in review and restarts the queue.
- Before retrying a dropped submission, check for a half-created one.

## Release gate

```sh
Scripts/test.sh --full --foreground    # with the desktop handed over; otherwise CI must have passed on this exact SHA
LOUPPE_CRASH_CHECK=1 Scripts/test.sh --filter CrashBoundaryTests
LOUPPE_REAL_TRASH=1 Scripts/test.sh --filter CleanUpWorkerSafetyTests
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer ./build_app.sh --app-store
./Scripts/package_app_store.sh --application-identity '…' --installer-identity '…'
```

Packaging requires the correct team’s Store certificates. App Store Connect
requires an authorized account and complete listing/review fields.

See [7 October readiness](Archive/2026-10-07/APP_STORE_READINESS_2026-10-07.md) for fixes,
validation, review notes, and remaining acceptance gates. Developer ID signing
can test sandbox permissions locally; upload requires Apple Distribution and
installer signatures.
