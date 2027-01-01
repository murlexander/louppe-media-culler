# Home

Home is one page: cards and cameras, then Dates, Trips, Albums and Media Types. About and Support is at the end.

- **Cards and cameras.** A connected device is a pill in the app’s color beside Choose Folder. It says how much is on it, or how many photos are left to import. See [Cards](Cards.md).
- **Dates.** Today, Last 3 Days and Last 5 Days count today as a day. Custom asks for a first and a last day. In a wide window these two stand in the line itself. A button is dimmed when its days hold nothing but pictures that the grid hides.
- **Calendar.** The heading Dates opens every month with photos, the newest at the bottom. A tap opens a day. After Select, the first tap is one end and the second the other, and Open says how many photos lie between them.
- **Trips.** The newest stand on Home, in full rows: about five, at most six. The heading opens all of them under their years, with a map. A tap on the map opens it on the whole screen, and a pin there opens its trip.
- **Albums.** About ten, at most twelve: your own with the newest photos first, then shared ones. The heading opens every album and folder, in the order of Photos.
- **Media Types.** Videos, Selfies, Live Photos, RAW and the like, those that hold something.

A number of photos and videos together says “items”. Days follow the Date Format of the device. A trip without a place is named after its days. Each opens in the same [grid](Grid.md).

People & Pets is missing because Photos does not give it to apps. Put the photos of a person into an album in Photos, and the album appears here.

With access to selected photos only, Home shows what those photos hold, and the app can’t make albums.

## How trips are found

Home is the place with photos on the most different days within four months. A run of days more than 60 km from it is a trip when it holds at least 12 photos. A travel day gives the trip only the photos taken away from home. Days without places count when they hold at least four photos and three times the usual number. Up to two quiet days may lie inside a trip.

Names and time zones come from a list of about 65,000 towns inside the app, because Apple’s geocoder needs the network. The numbers are in `Model/Trips.swift`.

## The start

The order is in `LouppeApp.init` and `Support/Launch.swift`:

1. The marks, the permission for Photos and the first look at the library.
2. After the first frame: the search for cards, the letter and the question about counts.
3. Once Home is complete: StoreKit and sending counts.

iOS may run the app before the first unlock after a restart, when files and permissions look empty. So nothing is read until the app is opened, and marks, the letter and the counts are never saved before what was there has been read.

Three files in Caches make the next start quick. None is in a backup, and all are kept only with access to all photos.

| File | What it holds |
| --- | --- |
| `home.json` (`HomeMemory`) | The names, counts and covers Home showed last time |
| `home-covers-1` (`CoverPack`) | The pixels of those covers, at most about 9 MB |
| The photo list (`LibraryMemory`) | Dates, places and sizes of all photos, and how far Photos’ own history had been read |

Rules for them:

- They are never a source for a mark, an import or a deletion. Those ask Photos itself.
- The first question to Photos is whether the remembered covers still exist. One that was deleted or hidden leaves the screen at once.
- The list must agree with Photos in number, first and last photo, or everything is read again. Once a day the whole list is compared.
- Raise `HomeMemory.version` when a build writes names, dates or fields in another way.

Nothing on Home moves while the library is read. Each part keeps the room it had last time, and a change of size waits until it can’t be seen. What did change places takes no tap for 0.35 seconds.

When iOS closed the app in the background, the next start leads back to the trip, album or days that were open, at the same rows. Not for a card, and not after the app was swiped away.

## Tips and the letter

Louppe is free and no function is locked. The tips under About and Support are three App Store purchases, shared with the Mac app. A tip of any size unlocks colors, for fun, and nothing else: seven colors and the system’s picker. The color changes what can be tapped, never Yes, No or gray text. `Accent.swift` keeps every color as light as lavender, so contrast is never lower.

The app finds a tip again in the purchase history, also after a new install, so there is no Restore Purchases. Once known, it is kept on the device.

A short letter from Alex leads to the tips:

- The first comes after five days with a Yes or No, and at least two weeks after the first of them. The next ones need five more such days and six weeks, and have Don’t Ask Again.
- A tip or Don’t Ask Again ends the letters.
- It opens a second after a quiet Home, never beside a card, an import or a message. Opening anything first leaves it for the next visit.

## Anonymous counts

In the visit after the first Yes or No, Home asks once whether to share anonymous counts. Nothing is sent before Share. Then the app sends five, each at most once:

1. The choice to share.
2. The first mark.
3. A mark on a later day within 30 days.
4. The first import, album, share or deletion that finished whole.
5. The first camera or card.

A request holds the name of the count, `ios` and a week. It has no cookies and no ID. The switch stays under About and Support. Only the App Store version sends: TestFlight, App Review and test builds never do (`Support/Counts.swift`).
