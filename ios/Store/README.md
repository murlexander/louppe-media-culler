# App Store release for iPhone and iPad

The app is called Louppe. It shares the Mac app’s App Store record (6820131477), so buyers see one Store page (Alex approved 26 December 2026). Version 1.0 for iOS is a draft there with manual release. Build 1126 is in TestFlight since 30 December, approved by Apple, with a public link. An App Store submission or release still needs his yes right before it.

| Part | State |
| --- | --- |
| Name, subtitle, category, age rating, privacy page address, price, countries | Shared with the Mac app. A change here changes the Mac page too. |
| Description, promotional text, keywords | `listing.py` has the text for the app as it is, in 11 languages. The draft still has the older one. Edit `listing.py`, run it, then run `fill_draft.py`. No native speaker has read the text outside English. |
| Review notes | `review-notes.txt` is for the app as it is. The draft still has the older text. `fill_draft.py` enters both. |
| Tips | The Mac app’s three products, approved by Apple. Nothing to add. |
| App Privacy answers | Shared: Product Interaction for Analytics, not linked, no tracking, from the release of Mac 1.16 or of the first mobile version with counts, whichever comes first. |
| Export question | Answered in the app: it uses no encryption of its own. |
| Privacy policy | Live on louppe.eu in six languages since 28 December 2026, without videos and the map. The text with both is on the branch `ios-store-privacy` of the website. |
| Build | 1.0 (1126), commit 1d379249, is in TestFlight for both groups, as 1.0 (1104) was before. No build is chosen in the App Store draft. |
| Screenshots | The 132 in the draft show an older app. [pictures.md](pictures.md) has what to retake. |
| Accessibility labels | Not declared. Test on devices first. |

## Screenshots

The set, its sources and its scripts are in `louppe/media-library/2026-12-27-mobile-store/`; its README says how to retake and upload them. Retake them if the app looks different at release. [pictures.md](pictures.md) has what is out of date now, and the run that replaces it.

Apple needs one set for iPhone (1206 × 2622 or 1320 × 2868) and one for iPad (2064 × 2752), up to ten each, without transparency. From April 2027, Apple also asks for both iPhone Duo displays (1398 × 2034 and 2007 × 2853).

## Sharing

The Store text and the privacy page say that Photos may fetch an original from iCloud for a photo or video that is shared (Alex approved 26 December 2026), and for a video after a tap on Play.

## Before submitting

[review-check.md](review-check.md) has the reasons, by guideline. **Agent** needs nobody. **Yes** is an agent after Alex’s yes. **Alex** is Alex on a device.

1. **Yes.** Rename the button “Allow Cameras and Cards”, in the app and in `review-notes.txt`.
2. **Agent.** Stop changing screens. Read `listing.py` and `review-notes.txt` against the app, run `listing.py`, `Tools/test.sh` and `Tools/archive.sh --check`, and commit.
3. **Agent.** Take the pictures from that commit, as in [pictures.md](pictures.md).
4. **Agent.** Run `Tools/archive.sh` and upload the build to TestFlight.
5. **Alex.** With that build, leave a tip with Apple’s test account, and check that a tip left on the Mac is known on the phone. Record the screen for half a minute: plug in a camera, mark, import.
6. **Yes.** Publish the privacy page: merge `ios-store-privacy` into the website’s `main`, set its date to that day in all languages, run the site’s checks and push. `site-1.16` changes the same page.
7. **Alex.** Sign in to App Store Connect. It lasts about a day, so steps 8 and 9 follow at once.
8. **Yes.** In App Store Connect:
   - Run `fill_draft.py`, then the `upload.py` of the pictures.
   - Take the stars out of the Japanese, Chinese and Arabic subtitles. The Mac page changes too.
   - Set the App Privacy answers to those in the table above, and answer the two new age rating questions with No.
   - Check the EU trader status, the support address, the copyright line and the contact for review.
   - Choose the build and attach the recording.
9. **Yes, right before.** Submit, with manual release.
10. **Yes, right before.** Release it once Apple has approved it. Then drop the line in the Mac app’s 1.16 letter that says it is coming.
