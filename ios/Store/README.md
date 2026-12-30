# App Store release for iPhone and iPad

The app is called Louppe. It shares the Mac app’s App Store record (6820131477), so buyers see one Store page (Alex approved 26 December 2026). Version 1.0 for iOS is a draft there with manual release. Build 1126 is in TestFlight since 30 December, approved by Apple, with a public link. An App Store submission or release still needs his yes right before it.

| Part | State |
| --- | --- |
| Name, subtitle, category, age rating, privacy page address, price, countries | Shared with the Mac app. A change here changes the Mac page too. |
| Description, promotional text, keywords | In the draft in 11 languages. Edit `listing.py`, run it, then run `fill_draft.py`. No native speaker has read the text outside English. |
| Review notes | The draft has the older text without the counts. Enter `review-notes.txt` again before submitting. |
| Tips | The Mac app’s three products, approved by Apple. Nothing to add. |
| App Privacy answers | Shared: Product Interaction for Analytics, not linked, no tracking, from the release of Mac 1.16 or of the first mobile version with counts, whichever comes first. |
| Export question | Answered in the app: it uses no encryption of its own. |
| Privacy policy | Live on louppe.eu in six languages since 28 December 2026, with the five counts and sharing. |
| Build | 1.0 (1126), commit 1d379249, is in TestFlight for both groups, as 1.0 (1104) was before. No build is chosen in the App Store draft. |
| Screenshots | In the draft: six for iPhone and six for iPad in each of 11 languages. |
| Accessibility labels | Not declared. Test on devices first. |

## Screenshots

The set, its sources and its scripts are in `louppe/media-library/2026-12-27-mobile-store/`; its README says how to retake and upload them. Retake them if the app looks different at release.

Apple needs one set for iPhone (1206 × 2622 or 1320 × 2868) and one for iPad (2064 × 2752), up to ten each, without transparency. From April 2027, Apple also asks for both iPhone Duo displays (1398 × 2034 and 2007 × 2853).

## Sharing

The Store text, the draft and the privacy page all describe sharing, and that Photos may fetch an original from iCloud for a shared photo (Alex approved 26 December 2026).

## Before submitting

0. The app now shows Apple’s map of trips, videos and a bin in the viewer. The Store text, the privacy page and the Store screenshots do not say or show that yet.
1. Read `listing.py` and `review-notes.txt` against the final app, then enter the review notes in the draft.
2. The Japanese, Chinese and Arabic subtitles promise star ratings, which only the Mac app has. Drop the stars from these three subtitles, or App Review may object. That also changes the Mac page.
3. Try a tip with Apple’s test account on a real device, under the Store’s bundle ID. Check that a tip left on the Mac is known on the phone.
4. Update the App Privacy answers with the first release that has counts.
5. If the app changed after build 222, run `Tools/archive.sh` and upload the new build. Choose the build in the draft, and ask Alex before submitting it to the App Store.
6. Once the app is out, drop the line in the Mac app’s 1.16 letter that says it is coming.
