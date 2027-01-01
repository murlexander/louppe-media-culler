# App Store release for iPhone and iPad

The app is called Louppe. It shares the Mac app’s App Store record (6820131477), so people see one Store page. Uploading to TestFlight, submitting and releasing each need the owner’s yes.

| File | What it is |
| --- | --- |
| `listing.py` | Description, promotional text and keywords in 11 languages. Running it checks Apple’s limits and writes `listing.json` |
| `review-notes.txt` | What App Review reads, at most 4,000 characters |
| `fill_draft.py` | Puts both into the iOS draft in App Store Connect, and reads them back. It never submits |
| [review-check.md](review-check.md) | The app against Apple’s guidelines |

No native speaker has read the text outside English.

## Shared with the Mac app

A change to one of these changes the Mac page too: name, subtitle, categories, age rating, privacy page address, price, countries and App Privacy answers. The three tips are the Mac app’s products.

The App Privacy answers are Product Interaction for Analytics, not linked to the person, no tracking. They must be right before the first version with counts is released, on either platform.

## Pictures

Apple needs one set for iPhone (1206 × 2622 or 1320 × 2868) and one for iPad (2064 × 2752), up to ten pictures each, without transparency. From April 2027, Apple also asks for both iPhone Duo displays (1398 × 2034 and 2007 × 2853).

The set shows the app as it is, so retake it when a screen changes. Use only photos that are yours to publish, with no people and nothing private. Eight scenes, each under a caption in the language of the page:

| Scene | What it shows |
| --- | --- |
| `01-choose` | A trip in the grid, with photos marked Yes and No |
| `02-yes-no` | A photo in the viewer, marked Yes |
| `03-sharp` | The same view, zoomed in |
| `04-import` | A camera’s card with photos and a video marked Yes |
| `05-home` | Home with the card, the trips and two albums |
| `06-album` | The photos marked Yes on their way into an album |
| `07-map` | The large map of trips |
| `08-video` | A video while it plays |

The app is in English only, so every page shows the English app.

## The release, in order

1. Stop changing screens. Read `listing.py` and `review-notes.txt` against the app. Run `listing.py`, `Tools/test.sh` on an iPhone and an iPad mini, and `Tools/archive.sh --check`. Commit.
2. Take the pictures from that commit.
3. Run `Tools/archive.sh` on that commit. The build number is the number of commits, and the build has the Mac app’s bundle ID, so it updates what TestFlight installed. Upload it.
4. With that build on a device, leave a tip with Apple’s test account. Record half a minute with a real camera: plug in, mark, import.
5. In App Store Connect: run `fill_draft.py`, upload the pictures, enter the subtitles of `listing.py`, check the App Privacy answers and the age rating, choose the build and attach the recording.
6. Submit with manual release, after the owner’s yes.
7. Release it once Apple has approved it, after another yes.

The Store text and the privacy page both say what may come from iCloud: the originals of photos and videos that are shared, and a video after a tap on Play. Change them together.
