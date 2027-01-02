# Automatic updates

This guide covers direct downloads. The [Store build](APP_STORE.md) has no Sparkle.

Maintain both GitHub and App Store releases for each version. Alex’s policy,
confirmed 15 October 2026, is to publish the GitHub build as soon as its signed,
notarized archive and update feed are ready; Apple’s Store review can finish later.
GitHub downloads use Sparkle updates and optional Revolut tips. Store builds use
Apple-delivered updates and optional StoreKit consumable tips. All features stay
free in both builds; tips never unlock features or create a subscription.

Sparkle 2.10.1 checks daily, downloads in the background, and installs on quit.
**Louppe → Check for Updates…** checks manually; **Settings…** controls
automatic checks and downloads.

## Security

- HTTPS serves `appcast.xml` from the repository root on `main`. Installed apps
  have that address built in, so the file never moves.
- Sparkle Ed25519 signs the feed and archive; verification precedes extraction.
- Public apps use Developer ID, hardened runtime, and a stapled notarization
  ticket for offline Gatekeeper checks.
- Only the public key is embedded. The private key stays in the release
  owner’s Keychain account `com.alexandermarkin.louppe`.

Public key:

```text
ZT/Kv98/mVd/uo2iUyBb0Gj0ShZqZ+FdfthHBjyH86k=
```

Keep an encrypted private-key backup outside the repository. After a build,
locate and export it (use the path returned by `find`):

```sh
GENERATE_KEYS="$(scratch="${LOUPPE_SCRATCH_PATH:-}"; source Scripts/lib/xcode_env.sh
  find "${scratch:-$LOUPPE_RELEASE_SCRATCH_PATH}/artifacts" -path '*/Sparkle/bin/generate_keys' -print -quit)"

"$GENERATE_KEYS" \
  --account com.alexandermarkin.louppe \
  -x /secure/offline/location/louppe-sparkle-private-key
```

Losing the key prevents existing builds from accepting normal signed updates.
Never commit or upload it. Sparkle’s public binary uses its official SHA-256;
builds disable optional Keychain credential lookup and need no GitHub login.

## Release

Publishing, tagging and submitting each need Alex's yes. A new Store submission replaces
one still in review, so settle that first. Run the commands from `mac/`.

1. **Version.** Bump `VERSION` once per release, finish the `CHANGELOG.md` entry
   `## <version> (<build>) — <date>`, push fast-forward to `origin` and wait for green CI.
2. **Tests, on that commit.**
   - The full suite with the suites that raise windows, `Scripts/test.sh --full --foreground`,
     only after 300 seconds without input and with the desktop handed over. Then the four
     gates, `Scripts/test.sh --gates`.
   - `LOUPPE_CRASH_CHECK=1 Scripts/test.sh --filter CrashBoundaryTests` and
     `LOUPPE_REAL_TRASH=1 Scripts/test.sh --filter CleanUpWorkerSafetyTests`. Before
     [#7](https://github.com/murlexander/louppe-media-culler/pull/7) is merged, run
     `Tests/run_performance_checks.sh` instead.
   - Bring `verify-louppe` up to date with pstack's `maintain-verification-skill` pass,
     from `cursor/plugins/pstack/skills/`.
   - The [checks by hand](RELEASE_CHECKS.md) that the release touches. Name the ones that
     weren't run.
3. **Build for direct download.** The Mac's default toolchain is the Command Line Tools,
   which can't build SwiftUI macros, so set the environment first. The release scratch
   folder is in `/private/tmp`, which is cleared at restart, so run all of this in one
   session.

   ```sh
   source Scripts/lib/xcode_env.sh
   export LOUPPE_SCRATCH_PATH="$LOUPPE_RELEASE_SCRATCH_PATH"
   ./build_app.sh --developer-id 'Developer ID Application: SAMO DANNI EOOD (P6F95J4ZPA)'
   ./Scripts/notarize_release.sh --keychain-profile louppe-notary
   ./Scripts/prepare_update_feed.sh
   ./Scripts/verify_release.sh --publishing
   ```

   `notarize_release.sh` submits and staples the app, then makes the ZIP again from
   exactly that app. Keep `dist/notarization.json` and `dist/notarization-log.json` as
   evidence. They record request IDs and results, without credentials. Keep the app, ZIP,
   notarization files and feed in
   `dist/release-preparation/<version>-<build>-<date>/direct/`.
4. **Publish.** Never recompress or replace either archive after the feed was made.

   ```sh
   git tag -a v<version> <commit>
   git push origin v<version>
   gh release create v<version> <Louppe.zip> <Louppe-update.zip> \
     --title "Louppe v<version>" --notes-file <notes> --verify-tag --latest
   ```

   Then commit and push `appcast.xml` at the repository root. The Homebrew workflow
   retries its push if the feed commit lands first. Rerun it only if all five attempts
   fail. Check the hash of the public ZIP, that the feed's enclosure downloads
   `Louppe-update.zip` and both assets have the same SHA-256, the feed's bytes, both
   Sparkle signatures, the latest-download link and the six website pages.
5. **Update from the previous version, before announcing.** Once the Mac is idle, upgrade
   an isolated copy of the previous public archive with the kept headless Sparkle driver:
   `headless-update.swift` and `run-idle-checks.sh` in `sparkle-check/` of the newest
   release-preparation folder, with updated paths. Link it to the previous archive's
   Sparkle, sign it with the Developer ID identity, keep it outside iCloud, and compare
   `Contents/`.
6. **Install it here.** After the gates, replace `/Applications/Louppe.app` with the
   released archive. Wait until Louppe isn't running and never quit it for Alex. Keep
   preferences.
7. **Build for the App Store.** Use a new shell, so that the scratch path of the direct
   build isn't shared, and a detached checkout of the tag. See
   [App Store](APP_STORE.md) for what Apple needs.

   ```sh
   ./build_app.sh --app-store
   ./Scripts/verify_release.sh --app-store
   ./Scripts/package_app_store.sh \
     --application-identity 'Apple Distribution: SAMO DANNI EOOD (P6F95J4ZPA)' \
     --installer-identity '3rd Party Mac Developer Installer: SAMO DANNI EOOD (P6F95J4ZPA)'
   ```

   Hand the path, SHA-256, size and commit of the package to whoever does the App Store
   work. Alex clicks Deliver in Transporter.
8. **Update the [backlog](../../BACKLOG.md).** The GitHub release and the tag message are
   the record.

Each release carries the same ZIP twice. `Louppe.zip` is the one the website,
README and Homebrew cask download; `Louppe-update.zip` is only the feed's
enclosure. Identical bytes keep one EdDSA signature, and GitHub's per-asset
download counts then separate new downloads from Sparkle updates. The
versioned tag makes both URLs unique. Publishing verification fails if
`dist/Louppe-update.zip` is missing or differs from `dist/Louppe.zip`, or if
the feed points anywhere else.
The feed includes only the current changelog and no deltas. Publishing checks
version/build, ZIP length/signature, feed signature, URL, minimum macOS,
framework, Developer ID, hardened runtime, notarization, Gatekeeper, and app
signature. Both apps must contain all six source-matching string and plural catalogs.
Feed preparation and publishing verification check build order against release
tags as well as the feed, so regenerating the feed cannot hide a reused build.
Fetch release tags when using a shallow checkout.
Stable releases also update [Homebrew](HOMEBREW.md).

## GitHub release notes

Follow [the 1.9.0 note](https://github.com/murlexander/louppe-media-culler/releases/tag/v1.9.0):
title `Louppe vX.Y.Z`, Alex’s opening, a few **What’s new** bullets,
**Download** instructions with minimum macOS, and a changelog link
(`blob/vX.Y.Z/mac/CHANGELOG.md`, which had no `mac/` up to 1.15.0).
Begin the changelog entry and the GitHub release notes with the same two or three
sentences as Alex: how this version gets someone to their best photos faster.
On GitHub only, end that opening with
`If it saves you time, you can [support my work](https://revolut.me/murlexander).`
The changelog also shows in the update window, which never asks for support.
Each bullet starts with what the person can now do sooner or more easily, then
names the feature. Keep the support request in the opening; omit tipping and
cross-distribution payment explanations from the bullets.
Keep beta limits and safety caveats that affect users; put technical detail in
the changelog. Check signing claims for each version: before 1.8.0, first
launch needed right-click; 1.8.0 onward is signed and notarized.

## Local checks

`build_app.sh` embeds Sparkle with its versioned symlinks, signs the full app,
and creates the release ZIP.

```sh
codesign --verify --deep --strict dist/Louppe.app
otool -L dist/Louppe.app/Contents/MacOS/Louppe
plutil -p dist/Louppe.app/Contents/Info.plist
./Scripts/verify_release.sh

# The build's scratch path, resolved as the scripts do, in a subshell so the
# caller's environment stays unchanged.
SPARKLE_TOOLS="$(scratch="${LOUPPE_SCRATCH_PATH:-}"; source Scripts/lib/xcode_env.sh
  find "${scratch:-$LOUPPE_RELEASE_SCRATCH_PATH}/artifacts" -type d -path '*/Sparkle/bin' -print -quit)"
"$SPARKLE_TOOLS/sign_update" \
  --account com.alexandermarkin.louppe \
  --verify ../appcast.xml
```

Unpublished local builds are absent from the committed signed feed and are
never offered by automatic checks.
