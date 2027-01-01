# The app against Apple’s review guidelines

Read on 31 December 2026 against the [guidelines](https://developer.apple.com/app-store/review/guidelines/) as updated on 16 October 2026, and against the app again on 2 January 2027. The heaviest risk comes first.

## To do before submitting

| Guideline | What causes it | What it needs |
| --- | --- | --- |
| 2.3 and 2.3.3, accurate metadata and screenshots in use | Every picture in the draft shows an older app, and its text is older too. | A new set of pictures from the build that is submitted, and `fill_draft.py`. |
| 2.3 and 2.3.7, names and subtitles | Three subtitles promise star ratings, which only the Mac app has: Japanese “RAW+JPEGペア・動画再生・星評価”, Chinese “JPEG 配对、视频选片与星级评分” and Arabic “عرض RAW وJPEG وتقييم بالنجوم”. | “RAW+JPEGペア・動画を選別”, “JPEG 配对、照片与视频选片” and “عرض RAW وJPEG والفيديو”. Alex approved them on 31 December 2026. They are in the files and still have to be entered in App Store Connect, where the Mac page changes too. |
| 2.1, hardware that review needs | Review has no camera on a cable. | `review-notes.txt` says how to try the import with a folder. A short recording with a real camera, attached in App Store Connect, shows the rest. The notes mention it, so take that sentence out if none is attached. |
| 5.1.1(i), privacy policy | The page says that tips unlock no features. On iPhone and iPad a tip of any size unlocks colors. It also doesn’t mention Guess Location, which adds a place to an imported photo. | The page says both before the app is released. |
| 5.1.2 and the App Privacy answers | The privacy manifest declares Product Interaction for Analytics, not linked and no tracking. | The answers in App Store Connect say the same before the first version with counts is released. |
| 2.3.6, age rating | Apple added two questions on 16 November 2026: Shared Location, and Dating and Relationships. | No to both. All apps must have answered by 12 January 2027. |

## Weaker, left as it is

- English “Rate & sort RAW, JPEG, video”, German “… bewerten” and Brazilian “Avalie …” say “rate”. Yes and No are a rating of a kind. French, Spanish and Hindi say nothing of the sort.
- 5.1.1(iii) asks for the system’s photo picker where that is possible. The app needs the whole library for trips, albums and deleting. `review-notes.txt` says so.
- 2.3.7 keeps prices out of names, subtitles, screenshots and previews. “Free” stands only in the promotional text.

## No risk found

- **Deletion.** No guideline speaks of deleting photos. Every deletion goes through PhotoKit, so iOS asks each time. “Delete No and Unmarked” has a question of the app before that, and is there only once a photo is marked Yes.
- **Tips.** 3.1.1 allows in-app purchases that tip the developer. A tip of any size unlocks colors and nothing else, and the page says so. 3.1.1 also asks for a way to restore “any restorable in-app purchases”. Apple’s documentation does not count consumables among them, and [`sync()`](https://developer.apple.com/documentation/storekit/appstore/sync()) says that a new install has all transactions by itself. The app reads them, so it has no Restore Purchases button. If review asks for one, it calls `AppStore.sync()` after a tap.
- **The question about counts.** 5.1.1(ii) asks for consent and an easy way to take it back. Share and Don’t Share have equal weight, and the switch is under About and Support. Nothing is sent in App Review.
- **The letter.** It asks for a tip and never for a rating, so 5.6.1 does not apply.
- **Minimum functionality, 4.2.** The app works without an account, a camera or the network.
- **Privacy manifest.** It now has the reason `85F4.1` as well, because the import sheet shows the free space.
- **Permission texts.** They now name videos and what the app does with the access.
- **Guess Location.** It is off at first and works on the device, from the places of the person’s own photos. It does not ask for the location of the device, so there is no permission text for it.
- **Map.** Apple does not ask developers to declare what MapKit collects. The privacy page describes it.
- **Export.** The app answers the question itself: it uses no encryption of its own.
- **EU trader status.** Apps and updates in the EU need it. The account’s was confirmed in October 2026.

Not visible from the files: whether the iOS draft has a support address, a copyright line and a contact for review.
