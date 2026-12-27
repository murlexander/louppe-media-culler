# App Store release for iPhone and iPad

The app is called Louppe. It shares the Mac app’s App Store record (6820131477), so buyers see one Store page (Alex approved 26 December 2026). Version 1.0 for iOS is a draft there with manual release. Alex approved the TestFlight upload and Apple’s beta review on 26 December at 23:13. An App Store submission or release still needs his yes right before it.

| Part | State |
| --- | --- |
| Name, subtitle, category, age rating, privacy page address, price, countries | Shared with the Mac app. A change here changes the Mac page too. |
| Description, promotional text, keywords | In the draft in 11 languages. Edit `listing.py`, run it, then run `fill_draft.py`. No native speaker has read the text outside English. |
| Review notes | In the draft, from `review-notes.txt`. |
| Tips | The Mac app’s three products, approved by Apple. Nothing to add. |
| App Privacy answers | Shared: Product Interaction for Analytics, not linked, no tracking, from the release of Mac 1.16 or of the first mobile version with counts, whichever comes first. |
| Export question | Answered in the app: it uses no encryption of its own. |
| Privacy policy | Branch `site-mobile` in the website repository, on top of `site-1.16`. It must be live before the app is submitted. |
| Build | `Tools/archive.sh --check` passes or names what is wrong. Signing is untested. |
| Screenshots | Missing. See below. |
| Accessibility labels | Not declared. Test on devices first. |

## Screenshots

Apple needs one set for iPhone (1206 × 2622 or 1320 × 2868) and one for iPad (2064 × 2752), up to ten each, without transparency. The iPad mini’s own size is not accepted for it, so use a 13-inch simulator. From April 2027, Apple also asks for both iPhone Duo displays (1398 × 2034 and 2007 × 2853).

Take them when the new Home screen, the single sorting view and Delete No are finished. Use photos Alex took and may publish, without recognisable people. Planned order:

1. Choose the photos to keep: the grid of a trip with a few Yes and No marks.
2. Yes or No, one photo at a time: the sorting view.
3. See which one is sharp: two similar photos, zoomed in.
4. Import only your keepers: a camera card with marked photos.
5. Your trips are already here: the Home screen.
6. Straight into an album: the picks in order.

## Sharing

The Store text and the website’s privacy section describe sharing, and that Photos may fetch an original from iCloud for a shared photo (Alex approved 26 December 2026). The draft in App Store Connect still has the text without it. Run `fill_draft.py` when the first build with sharing is ready, and not before.

## Before submitting

1. Merge the finished app, and read `listing.py` and `review-notes.txt` against it. They already mention deleting photos marked No, which was still being built on 26 December.
2. The Japanese, Chinese and Arabic subtitles promise star ratings, which only the Mac app has. Drop the stars from these three subtitles, or App Review may object. That also changes the Mac page.
3. Try a tip with Apple’s test account on a real device, under the Store’s bundle ID. Check that a tip left on the Mac is known on the phone.
4. Publish the privacy page.
5. Run `Tools/archive.sh` for the final build, and ask Alex before submitting it to the App Store. After the first upload, iOS can’t be removed from the record any more.
6. Once the app is out, drop the line in the Mac app’s 1.16 letter that says it is coming.
