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
Edit the prompt in `Packaging/InfoPlist/*.lproj`; English fills Info.plist.
Optional iCloud downloads use PhotoKit after the person enables them. The app
requests no broad Pictures, Movies, Music, Full Disk Access, camera, microphone,
contacts, or accessibility permissions.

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
Album. Failed, partial, stopped and empty jobs and restores never count. Requests
wait for an active app with no file operation, recovery, or modal UI; Apple also
controls whether the prompt appears. The small UserDefaults counters stay on the
Mac. The direct download has no review flow.

## Build checks

`./Scripts/verify_release.sh --app-store` checks the loose app and archive
independently: sandbox, selected-folder read/write and bookmark entitlements;
valid `Packaging/PrivacyInfo.xcprivacy`; no Sparkle framework, link, or feed key;
matching version/build, Photography category, and both third-party notices.

The manifest declares no tracking or collection. Its reasons cover selected
media and cache timestamps, capacity display/write checks, elapsed timers, and
app preferences; all stay on the Mac.

## Before packaging

1. Test the exact Store build on a physical Mac: select a media folder, scan,
   reopen Recent, save ratings, Copy, Move, Trash/Undo, Organize, video/audio
   playback, waveform analysis, and recovery after cancelling Copy. Card
   removal or revoked access must show an actionable error and preserve media.
2. Check **Help → Privacy Policy** and About’s privacy link. Create the
   `com.alexandermarkin.louppe` App Store Connect record with `VERSION`,
   support URL `https://louppe.eu/`, and privacy URL
   `https://louppe.eu/privacy/`. Declare “does not collect data” only while
   true for every linked SDK. Set accurate age/category ratings and use media
   you own or have permission to show.
3. Explain **Choose Media Folder…** and supply sample media in review notes.
   Analysis is local. Only explicit Rename, Move, Organize, or Trash commands
   change original names or locations; XMP writes affect sidecars. Mention optional
   video/audio features and the Command Palette.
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
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer ./Tests/run_performance_checks.sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer ./build_app.sh --app-store
./Scripts/package_app_store.sh --application-identity '…' --installer-identity '…'
```

Packaging requires the correct team’s Store certificates. App Store Connect
requires an authorized account and complete listing/review fields.

See [7 October readiness](Archive/2026-10-07/APP_STORE_READINESS_2026-10-07.md) for fixes,
validation, review notes, and remaining acceptance gates. Developer ID signing
can test sandbox permissions locally; upload requires Apple Distribution and
installer signatures.
