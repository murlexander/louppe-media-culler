# Louppe for iPhone and iPad

An iPhone and iPad app for one job: finding the few to keep among 500 photos and videos of a trip. It works on the real Photos library and has no dependencies. It uses the network only for tips, which go through Apple, to let Photos download the original of a photo you share or a video you play, for Apple’s map of your trips, and for five anonymous counts after Share. It adds picks to albums and imports photos from cards and cameras. It never edits a photo, deletes only what you tell it to, and never changes anything on a card.

It has one window of any size, with the same bar at the bottom on iPhone and iPad. On a half-open iPhone Duo the photo in the viewer stands above the fold.

1. **Open a trip or an album.** The app finds trips from dates and places on the device. A run of busy days without places is offered by its dates, and Dates opens today, the last 3 or 5 days, or any other days.
2. **Scan the grid.** Every photo and video has its own tile. Screenshots, screen recordings, receipts and small web pictures are hidden. The filter panel says how many, and one tap shows them. The oldest photo is at the top and the newest at the bottom, where the grid opens. “The grid” below has the details. Pinch to change how many stand in a row: the tiles grow and shrink with the fingers, around the photo under them. With one in a row, each photo is whole and as wide as the screen. “Group Similar” in the filter panel puts near-identical shots and camera bursts into one tile with a count, and the app remembers that choice.
3. **Mark and open.** A tap on the ring in a tile’s corner marks the photo it shows. A tap on the photo opens it full screen. Hold a photo and it lifts out of the grid with Delete, No and Yes above it, or below it at the top of the screen: slide left for No or right for Yes and let go, slide to one of the three, or let go first and tap.
4. **Look closer.** Tap a photo. The viewer goes through every photo the grid shows, in place, and keeps the zoom. “Sorting in the viewer” below says how to mark there. With grouping on, it goes through the shots of a stack one by one like all others.
5. **Collect them.** The bar at the bottom counts the photos marked Yes and No. Tap ✓ to see only those marked Yes. The bar then has Add to Album, for a new or existing one, and Share. Tap ✓ again to go back to all photos, or to the unmarked ones if you came from there, at the same place. The album sheet closes when all of them are in the album, and stays when there is something to read, such as photos that are gone.

Undo works inside the open trip and shows what it took back, and says so when the filter hides that photo. “Clear All Marks” in the filter panel takes every Yes and No in the open trip, album or card away, also those of photos that the filter hides, and says before how many there are. It is one step for Undo, which lasts until the app is closed. A cloud marks photos whose original is in iCloud. The app reads their small local copies and downloads nothing, except when you share one.

**Keys on iPad.** The letters are those of Louppe on the Mac where both apps have the command. ⌘ held down lists the keys, and the menu bar has what the screen in front can do, dimmed where it can’t.

- **Home, trips and albums:** Tab and the arrows go from one to the next, and Return or Space opens. ⌘O chooses a folder.
- **Grid:** the arrows move a frame, starting at the newest photo in view. Page Up and Page Down, or ⌥ with an arrow, go a screen further, and Home and End, or ⌘ with an arrow, to the first and the last photo. Return and Space open. F is Yes and D is No. A shows all, P photos, V videos, U unmarked, Y Yes and N No. G turns grouping on or off. ⌘+ and ⌘− change the tiles. ⌘E adds the photos marked Yes to an album, or imports them from a card.
- **Viewer:** the left and right arrows, or J and L, go to the previous and the next photo, up and down to another group. Held down, they wait for the pictures. F and D mark and go on like the buttons. S goes close up and back, K plays a video, M mutes it, Delete asks about the photo. Space goes back to the grid.
- **Everywhere:** Escape or ⌘[ leads back, and Escape closes a sheet or the filter panel. Z or ⌘Z undoes, and ⌘S shares.

## The grid

Trips, dates, albums and cards all open in one grid, which follows Apple’s Photos.

- **Order.** Oldest on top, newest at the bottom. The grid opens at the bottom. Photos that all fit on the screen start at the top. Its newest photos are read from the moment a finger is on the trip or album, before the tap ends.
- **Rows.** There are no headings and no gaps between days. The rows line up on the newest photo, so the last row is always full and the empty places are at the start of the first one. Where everything fits, the first row starts at its first place instead.
- **The top.** Pictures run up under the title and the clock, and blur and fade there step by step, as in Photos. That is the soft scroll edge effect of iOS, on every page and sheet. iOS 27 ends it at a straight line unless an app asks for the soft one. In the grid and the calendar it reaches 32 points below the title. Under the title alone it ends so soon that white letters over a white photo have a contrast of 3.0 on iOS 27, and with the 32 points they have 4.4. iOS 26 darkens less the brighter the whole screen is, so over a screen of white photos it stays between 2 and 3. While the calendar slides in, iOS leaves the effect out, and a plain gradient stands in for it.
- **The line under the title.** At the bottom it says how many photos there are, and higher up the dates of the photos in view, by the clock where each was taken. With a filter on, and while a card is read or photos are grouped, it says that instead.
- **Sizes.** Upright, an iPhone goes from 1 over 2, 3, 4 and 6 to 8 photos in a row, and an iPad mini from 1 over 2, 4, 5, 6, 8 and 11 to 15. Another width gets the numbers whose tiles come nearest in size. As in Photos, an iPhone starts at 3 and an iPad mini at 5. Tiles under 84 points have no circle to mark with.
- **Coming back.** When iOS has closed the app in the background, the next start leads to the trip, album or days that were open, at the same rows and without a filter, and Home is one step back. After the viewer it is the row of the photo that was in view. Not for a card, not with a card connected, and not after the app was swiped away.
- **While it moves.** With three in a row on an iPhone, a tile asks for a little more than the small copy that Photos keeps, 360 pixels wide, and Photos would make each one from the large copy at fifteen times the work. So the tiles show the small copy as the grid opens and scrolls, and get their full size 0.4 s after it stops.
- **Holding a photo.** After 0.25 s the photo lifts, whole and a little larger, the rest goes dark, and a row stands above it: Delete over its left end, No and Yes over its right end. The row is at most 400 points wide, and wider than a narrow photo. Where the row would reach into the bar, it stands under the photo. A slide in the same touch chooses. To the side, 32 points are enough, left for No and right for Yes, wherever the elements stand, and that counts from the first moment. Otherwise the finger is on an element, or has gone towards No or Yes for part of the way, 44 to 96 points. Delete has to be reached, and so has an element that stands almost straight above or below the finger. Letting go without a move leaves everything open, and then a tap on an element chooses it, a tap on the photo opens it and a tap anywhere else closes. A lit element takes that mark away, as in the viewer. Delete is the viewer’s: the app says why a photo has to stay, and otherwise iOS asks. A photo on a card has no Delete. The other button of a mouse opens the same, and F, D, Delete, Return and Escape work while it is open. Photos that arrive wait until it has closed.
- **What a hold never does.** Nothing is chosen within 24 points of where the finger was as the elements came. The grid scrolls up and down, so a slide that way chooses nothing in the first 0.2 s, nor when the finger left its place within 0.15 s, straight between two elements, or by a slide that goes on 44 points beyond one, as a thumb that scrolls does. An element that came up under the finger counts once the finger has left it. For 0.35 s after a tap closed it, the grid takes no other tap. A touch that stops a moving grid opens nothing. On the ring the hold takes 0.4 s, so a slow tap still marks. The hold is about the photo that the tile showed as the finger came down: if the tile shows another by the time of the choice, nothing happens. A second finger, a call, a turn, another window size and leaving the app close it without a choice. A thumb that rests for less than 0.25 s and then scrolls, scrolls. One that rests longer and then slides slowly up and a little aside for 50 to 200 points does choose Yes or No: the photo has lifted and the element has lit by then, and Undo takes the mark back.
- **Photos that arrive.** At the bottom, the newest stays at the bottom. Higher up, the photos in view stay where they are, so older ones that a camera still gives out appear above without a move. While a finger is on the grid, while it runs on after a flick, and for a moment after a mark, arrivals wait.

Photos moves its columns during a fast scroll so that the first row is full too. Here the first row keeps its gap.

## Home

Home is one page: cards and cameras, then Dates, Trips, Albums and Media Types. It has no title and no bar, and it fades out under the clock. iOS 26 draws that only over a bar that holds something, and on the way back from a grid iOS 27 would blur the first heading, so the page has a bar with one blank point.

- **Cards and cameras.** What is connected is a pill in the app’s color, before Choose Folder in the same row. It says how much is on it or how many photos are left to import. A device that was pulled out or can’t be read has no color. With large text, or more devices than fit, they stand above Choose Folder.
- **Dates.** Today counts as a day, so Last 3 Days is today and the two days before. A button is dimmed when its days hold no photo but screenshots, which the grid hides. The days change at midnight while the app is open. Beside them on an iPad, one capsule holds a first and a last day of your own, each with its calendar, and the number of items between them, which opens those. Where the line has no room for these, as on a phone or with large text, Custom asks for them in a sheet.
- **Calendar.** The heading Dates opens every month with photos on a page of its own, the newest at the bottom, where it opens. A day shows the picture from the middle of its photos, and a tap opens the day in the grid. A day without photos, or with screenshots only, is a plain number. After Select, the first tap is one end and the second the other, a third starts again, and Open below says how many photos lie between them. The days are gathered away from the main thread from the list that Home already has, and only the pictures about to be seen are read. Until the whole library has been read, older months come in above and nothing in view moves. What arrives during a scroll waits for its end.
- **Trips.** The five newest. The heading, and See All under them when there are more, opens a screen with all of them, the newest first under their years. On top of it is a small map with every trip that has a place. A tap, a pinch or a drag to the side opens it on the whole screen. There a pin opens its trip. Pins that lie on each other show their number: a tap goes closer, or lists the trips when they went to the same place. Apple’s map shows about half of the world at most, so with trips farther apart it opens where most of them are.
- **Albums.** Ten covers with the number of items and how many are marked Yes. Your own albums come first, those with the newest photos before the others, and shared albums follow only when there are fewer than ten. The heading, and See All under them when there are more, opens a screen with every album: Favorites and your own albums and folders in the order of Photos, then shared albums and albums that a computer put there by cable. A folder opens on a screen of its own, and so do the folders inside it.
- **Media Types.** Those of Videos, Selfies, Live Photos, Portrait, Long Exposure, Panoramas, Time-lapse, Slo-mo, Cinematic, Bursts, Spatial, Animated and RAW that hold something, each with its number of items.

A count of photos and videos says “items” everywhere, as Photos does. Days stand in the short form of the Date Format that is set on the device, and a span leaves out what repeats: 2026.08.19 gives “2026.02.14 – 20” (`DayWords`). A trip without a place is named after its days, with the month in three letters.

An album or a media type opens in the same grid as a trip. Empty albums and folders are left out, and a burst counts once until you open the album. Screenshots and Screen Recordings are left out because the grid hides them. With access to selected photos only, Photos names just the albums those photos are in.

**What the start does, in order** (`LouppeApp.init`, `Support/Launch.swift`). First the marks, the permission for Photos and the first look at the library. Once the first frame is on the screen, the search for cards and cameras, the letter and the question about stats. StoreKit and the counts wait until Home has everything. iOS may run the app before the first unlock after a restart, when files, defaults and permissions can’t be read or look empty. Then nothing is read until the app is opened (`LouppeModel.begin`). Marks, the letter and the stats are never saved before what was there has been read.

The albums are read away from the main thread and follow changes in Photos. Those that Home shows are counted first and the others after them. After a change, only the photos and albums it touched are read again.

**What is kept for the next start.** The list of all photos (dates, places, sizes, no pictures) and the counts of your own albums stay in one file in the app’s caches, which no backup includes, together with the point that Photos’ own history had reached. The next start asks Photos what happened since. What it names is read again, and what doesn’t come back, because it was hidden or deleted, is dropped. The list also has to agree with Photos in number, first and last photo. If Photos can’t say, for example because its history no longer goes back that far, everything is read as on a first start. Media types and shared albums are counted each time. Once a day the whole list is compared with a full read. With access to selected photos only, or none, nothing is kept and the file is deleted. Deleting, importing and marking ask Photos itself and never this file.

In a simulator with 19,800 photos and 411 albums, Home was there 1.1 seconds after the start, 0.9 of which passed before the app’s own work began. Its albums came with it, all photos were read at 1.5, and the other albums at 3.4.

The covers of Home’s six trips and twelve albums are kept as pixels in one file, `Caches/home-covers-1` (`CoverPack`), at most about 9 MB, so that the first frame has them without decoding anything. The file is read by several threads in a few milliseconds. The first thing Photos is asked is whether these photos are still there: the cover of one that was deleted or hidden leaves the screen at once and the file is deleted, and one that was changed is read anew. Two seconds after Home is complete the file is written again, only if a cover is another or looks different. It exists only with access to all photos.

Home is drawn in the first frame, before Photos has been read. With access to all photos the app keeps what Home showed last time in `Caches/home.json` (`HomeMemory`): the six trips, twelve albums and the media types with their names, counts, cover identifiers and numbers of Yes, and the date of the newest photo for the Dates buttons. It holds no photo list and is never a source for a grid: a trip tapped before Photos is read opens a page that waits and becomes the grid of the trip Photos has now, the same one or the one that holds at least half of its days, and leads back to Home when there is none. An album opens by its identifier. What Photos says replaces the remembered lists in place, without a glide, and what changed places takes no tap for 0.35 s. The first thing asked of Photos is whether the remembered covers are still there, and a photo that was deleted or hidden leaves Home at once.

The file is written as soon as the trips, the first twelve albums and the media types are those of Photos and the marks are read, which is long before the last of several hundred albums is counted. It is written again after each look at the library and when the app leaves the front. It is deleted when photos are deleted here, when access is anything but all photos, and when it is damaged or from another language, region or time zone. An update leaves it in place: `HomeMemory.version` is raised when a build writes names, dates or fields in another way.

Nothing on Home moves while the library is read. A trip and an album each have a room of one size, whatever they hold: three pictures wide with four lines beside them, and a square with two lines of name and one of numbers. A longer name or a cover that is gone moves nothing. In the first frame each part is laid out for as many trips, albums and media types as last time. When the file is from another language or time zone, only those numbers are used. Without a file the page is laid out for six trips, twelve albums and six media types. The file also says whether there were more trips and albums than Home shows, so See All has its line from the first frame. When that is not known, the line stays empty until it is. Plain shapes stand where Photos has not answered yet. A part that turns out shorter, longer or empty keeps its room until he can’t see it change: a grid has covered Home for 0.6 s, the app is in the background, or the part begins below the window. Until then a part with more than its room shows what fits, and an empty one shows nothing. With selected photos nothing is kept, so trips, albums and media types appear together once all of them are known, with a wheel after a second. Two things still push the page down, because they are news and not loading: a card that is named at large text sizes, and the line about an import that was cut short. After iOS closed the app inside a trip, a still page with the trip’s name stands in the place of Home until the grid is there, and the grid takes no touch for 0.35 s. `POCKET_WAIT` holds the reading back by so many seconds in a test build. Test runs keep no such file.

The true trips come as soon as the newest photos have given Home six of them, and the older photos follow without moving anything on it. A trip whose first days may not have been read yet is held back until it is whole. With fewer trips, or with access to selected photos only, they wait for all photos.

**People & Pets is missing because Photos does not give it to apps.** PhotoKit has a folder called “People”, but it is for faces synced by a computer and comes back empty. Shortcuts cannot find photos by person. Photos’ own picker does show People & Pets, but photos are chosen there one by one, and an app cannot open it at a person. To sort the photos of one person, put them into an album in Photos. The album then appears here.

## Deleting

The bin in the viewer deletes the photo in view, whatever its mark:

- **A tap** asks right away. The question is iOS’s own, which no app can leave out.
- **A long press** takes the photo off the screen at once and shows the next one, in the direction you are going. iOS asks once about all of them when you close the viewer. Until then Undo brings them back, and what you don’t allow comes back to the grid, marked No. If the app is closed before, nothing is deleted, and they are marked No too.

The cover of a burst stays until the other shots are gone, and the app says why. The Delete key is a tap on the bin.

There are two ways to delete many, each shown with its count while there is something to delete:

- **Delete** with a number takes the photos marked No. It is at the right end of the bar while the grid shows only those: tap ✕ first. iOS asks before it deletes. When none are left, the grid goes back to what it showed before.
- **Delete No and Unmarked** is in the filter panel and leaves only the photos marked Yes. It is there once at least one photo of the grid is marked Yes, also one that the filter hides. The app asks first, with both counts, and then iOS asks.

These two take only photos that the grid shows and that match the filter now, and never one marked Yes. Hidden pictures count only while they are shown. With grouping on, the shots behind a cover count one by one. In an album, the photos go from Photos and not only from the album. Photos that iOS lets no app delete, such as synced and shared ones, are left out and counted. So is the cover of a camera burst while another shot of that burst stays: asked for a cover, iOS deletes the whole burst (seen on iOS 27.3), and asked for another shot only that one. If the marks, the filter or the library change before iOS asks, nothing is deleted and the app says so.

Deleted photos stay in Recently Deleted in Photos for 30 days, and only Photos can bring them back. Undo skips them: it takes back what a step did to the other photos. Their marks are kept, so a recovered photo has its mark again. On a card or camera there is nothing to delete with.

## Sharing

Share opens the system’s share sheet, for the photos marked Yes in the open trip or album, or for the one photo in the viewer. With a file type, Photos or Videos chosen, it takes only the picks of that choice, and so does Add to Album. On a card it takes the photos still to import, and once all are imported, those. It stands in the bar while only Yes is shown, in the viewer beside Undo, and on ⌘S. Marks stay as they are.

- **What goes out.** The photo as Photos shows it, with its edits, in full size and in its own format, and videos as videos. Of a RAW with a JPEG or HEIF beside it, the JPEG or HEIF goes out. A RAW alone, or a RAW whose file alone is marked Yes, goes out as RAW. A Live Photo goes out as a still, and slow motion as it was recorded, at full speed. The files keep what the camera wrote into them, also the place. They go out in the order of the grid.
- **From a card or camera** the files are copied, without an import. Once the card is unplugged, imported photos are shared from Photos. The sheet has no Save Image, because Import does that and remembers it.
- **From iCloud.** An original that is only in iCloud is downloaded by Photos, after the tap on Share and for those photos alone. `SharedFiles.mayDownload` allows it, used once, in `LibraryOriginals.copy`. The only other download is a video you tap Play on. A smaller copy never goes out in its place.
- **Before the sheet.** All files are made first, one after another, because an app can’t stop a share that is already on its way when a card is pulled. The button shows the progress and cancels. If something is missing, the app says how many and why, and offers to share the rest.
- **After it.** The files lie in the temporary folder `share`, which is emptied when the sheet is closed, and at the next start if the app was ended before. When the sheet is closed while AirDrop has the files, they stay for half an hour, because it may still be sending.

## Filters

The filter offers only what the trip or card holds.

- **The bar.** It is at the bottom, on iPhone and iPad alike. At the left are the filter button and ✓ and ✕ with the number of photos marked Yes and No, each while there are any. On a card with photos left to import, ✓ has no number, because Import says it. At the right is what can be done with the photos shown: Add to Album and Share while only Yes is shown, Delete while only No is shown, and on a card Import while something is left to import. Undo is at the top right while there is something to undo.
- **The panel.** The filter button becomes the panel, and the rest of the bar is gone until it closes. From the bottom up it has the marks, Photos and Videos, and the file types with their counts, videos among them, so that JPEG can be chosen with MOV. Above them are the switches and the ways to clean up. You can choose several file types. It stays open while you choose, and it is as high as what it holds: it scrolls only where that is higher than the screen. A tap beside it, a swipe down or Escape closes it. The sign is in colour while a type, hidden pictures or Unmarked is chosen, and the title says which.
- **Marks.** Yes, No and Unmarked combine with the other choices, such as unmarked videos, and the numbers follow: with Videos chosen, ✓ counts the videos marked Yes. A second tap on ✓ or ✕ goes back to all, or to Unmarked if that was on before. A photo you mark stays in view until you leave the viewer or change the filter.
- **RAW and JPEG separately or together.** A card shows each file as a tile with its own mark, the JPEG first and its RAW beside it, and the types are RAW and JPEG. On a card with pairs the panel has the other choice, RAW + JPEG as One Photo, and it is remembered for all cards. Each photo then counts under one type: “RAW + JPEG” has both files, “RAW only” and “JPEG only” have that file alone. Marks belong to files, so switching changes none. Seen together, a pair with one file marked Yes is Yes and says which file. A tap or a key then marks both files, and the next one clears them. An import brings only the files marked Yes: two of them become one photo. Photos keeps a pair as one item, so trips and albums do not have this choice.
- **Grouping.** “Group Similar” is in the panel. It hides nothing, so the sign keeps its colour.
- **Hidden pictures.** “Show 29 Hidden” in the panel puts them among the photos, each at its time, and a second tap hides them again.

The title says which filter is on and how many photos match it. After a filter, the grid returns to the place you had scrolled to, or stays at its end. A trip or card always opens without a filter.

An import brings every photo marked Yes, also those the filter hides. The import sheet says how many it hides.

## Sorting in the viewer

A photo changes in place, without a slide, and the zoom and the spot stay. Two near-identical photos are compared by going on and back, and one step back is as quick as one step on. Under the photo is a strip: a thumb wheel seen from the front, drawn by its ticks alone, one for each photo, with the photo in view in the middle. It is as wide as the photo’s part of the screen. A Yes stands higher and a No hangs lower, each in its colour. The ticks lie further apart where more than five minutes passed between two photos, and further still after five hours. No and Yes stand under the strip, with the counter between them. Undo and Share are at the top left and the bin at the top right. A video has a bar with Play, a line and Mute at the bottom. It plays in its place with sound, also in silent mode. Once muted, the next videos are muted too, until you turn the sound on or the app starts anew, and a muted video doesn’t stop your music. A video stops at the end or when you go on, and can be zoomed while it plays. Drag along the line to move through it. A video that is only in iCloud is downloaded by Photos after a tap on Play, and Stop ends that. Nothing is downloaded before the tap.

- **Swipe the photo** or the black around it to go on or back by one photo, however long or fast the swipe is. Swiping left goes on. The photo comes after 22 points. Turning round brings the one before, and so does a new swipe. A finger that rests for 0.2 s begins a new stroke.
- **Keep sliding, and the photo is the wheel.** A finger that carries on slowly for 35 points after its photo takes hold of the wheel under the photo and has it until it lifts, 17 points for each photo at any speed, as on the strip. Only travel under about 400 points a second counts toward the 35, or any travel once 0.3 s have passed since the photo came. The wheel follows the finger from the start, and leans a little after a swipe that goes on past its one photo.
- **Slide the strip** and the wheel turns with the thumb at once, 17 points for each photo.
- **Let the wheel run on.** A finger that has the wheel, on the strip or on the photo, has gone through four photos or more and is still quicker than 400 points a second lets it run on when it lifts, by 0.38 s of its speed and at most 25 photos, and it stops at a photo. A swipe across the photo never does that. A shorter flick on the strip stays one photo: for the first 0.25 s of a slide the photo waits at the first until the thumb has come to the fourth. A finger that lands anywhere stops the wheel at the photo in view, and marks nothing for its first 0.3 s. If it lands on Yes, No or the bin while photos still pass, it only stops the wheel, and so does a key. A slide down on the photo stops the wheel and closes the viewer. With Reduce Motion the wheel doesn’t run on, and stands still until the finger has taken hold of it.
- **Slide, then push.** Once another photo has come, move up for Yes or down for No in the same touch, and lift. The photo stays in view. Going one on and one back is enough. The photo shows what lifting will do.
- **Push on the strip.** There a push up or down marks without a slide before it. A tap on the right half of the strip goes on, and one on the left half goes back.
- **Slide straight down** on the photo or the black to go back to the grid, or tap the arrow at the top left. This never marks. Straight up does nothing. Escape, Space and the VoiceOver action Back to Grid close the viewer too.
- **Trackpad and mouse.** Two fingers on a trackpad turn the wheel, 17 points for each photo, wherever the pointer is. It runs on as every list on an iPad does and stops at a photo, or at once with Reduce Motion. A notch of a mouse wheel is one photo. Scrolling never marks and never closes the viewer. Zoomed in, it moves the photo, and over the strip it still goes through the photos. A click and a drag count as a finger, and the other mouse button does nothing.
- **Press No or Yes** to mark and go on: the next shot of a stack first, then the next stack. The app goes on away from the photo you marked before, or from the one you opened, so whoever starts at the newest photo goes back in time. The first and the last photo stay and say so. Pressing the lit button takes the mark away and stays, and Undo does not turn the way round.

A photo opens out of its tile and goes back into the tile of the photo that is in view by then, as one picture (`Flight.swift`). Pulled down, it stays under the finger and shrinks while the black and the buttons fade, and coming back up puts it back. The grid answers from the first frame of a closing, so a tap on another tile opens that one at once. The picture sets off before the viewer is made or taken down, so neither holds up its first frame. The black comes in with it, from a view of the flight that lies under the viewer until the viewer is black by itself. While he rests on a photo for 0.4 s, the grid under the viewer goes to its tile, so that the tiles there are read before the photo comes back to them; a run through photos moves nothing. Where the grid has no tile for the photo, because a filter hides it now, the picture shrinks and fades. A pinch or a scroll while it lands ends the landing with a short fade. With Reduce Motion the viewer fades in and out.

A touch that closes the viewer never marks, however it drifts, and one that has changed a photo never closes it. A swipe that curls up or down at its end keeps its photo, and once the finger has rested for 0.2 s a push is about that one. Zoomed in, one finger moves the photo about, and the strip and the buttons work as before. A finger that lands on a button or on Play belongs to that button.

A thumb that has the wheel, slides to an end of the photo or the strip and rests there waits a moment, then lets the photos run on, slowly at first. At each end of the list the wheel stops, and a line of text and its own tap in the hand say so, once in a touch.

Yes and No depend on how far the thumb is above or below the place where it landed, however many photos it has slid through since. Yes is 64 points above and No 48 below. Coming back to within 40 or 28 points takes the mark away before it is given, and the same push again removes a mark. Where the screen ends sooner than that, three quarters of the way to the edge are enough, at least 22 points. A thumb that slides draws an arc and drifts, so a decision only begins once it has gone 24 points mainly up or down. After a slide that rose by 40 points, No is 88 points down from there, because the landing counts.

A mark only goes to the photo the push began on. A thumb often swings aside as it sets off up or down, so a photo that came less than 0.18 s before the push does not count as seen, and the push goes back to the one before. That holds for photos that ran on by themselves too. A second finger on the screen, a turned phone or an interruption ends a push without a mark. A hand that has lain still on the screen for 0.3 s, as one that holds an iPad does, does not stop a push. Two thumbs that tap the strip in turn each go on or back one photo, also when one comes down before the other is up.

`LouppeTests/StrokeSimulation` plays strokes from landings all over six screens, from a phone to a 13-inch iPad on its side. Of 446,223 slides at up to 30 degrees and swings around a joint of up to 40 degrees, none marked, closed the viewer or lost its photo. At 35 degrees none marked, and 2 of 100 slides on the photo closed the viewer. From about 40 degrees on, a slide on the strip can count as a push. Of the pushes after a slide with up to 45 points of drift, at least 95 of 100 gave their mark, also with the wheel held on the photo, and none marked a neighbour or gave the other mark. Most of the others measured less than 24 points.

On its side, an iPhone or iPad has all buttons in one column at the right edge, and the photo takes the rest of the screen up to its top. The strip runs along the lower edge with its middle 38 points above it. Lower down a push for No gets so short that some slanted slides count as one. On an iPhone, Yes and No take the height that the others leave. Upright, the strip has the buttons under it.

VoiceOver reads the strip as one adjustable element. The photo has Yes, No, Next, Previous and Undo as actions, and VoiceOver says which photo came. F and D held down mark only one photo.

A press of Yes or No is about the photo that was on the screen when the finger came down, and one that stops the wheel is about none. A second press within a tenth of a second, or a second thumb that was down already, marks nothing. Undo comes back to the photo whose mark it takes away.

The viewer reads pictures ahead: the photo in view, then five in the direction of travel and two behind, nearest first. A photo more than six away stops being read, and on a card it leaves the line at once. Of the photos that still wait for the card, the one in view is read first. Going back and forth between two photos stops nothing, so a slow card never begins a photo again. Until its picture is there, a photo shows the smaller one from the grid, never the photo before it. A card that comes back is asked again for what it had not given out.

Zoomed in past 1.3 times, the viewer keeps three large pictures, up to 4096 pixels on the long side: the photo in view and the one on either side. Flicking between them stays sharp at the same zoom and spot. They are let go when you zoom all the way out and when the app leaves the screen, and are read again on return. A photo edited in Photos, or one whose card was pulled and put back, has its large picture read again. On a card, the large picture of a photo is read after the pictures that fill the phone.

Measured in the simulator on a test card of 46 shots, from the touch to the frame that carries the new photo: a median of 40 to 44 ms for one flick, on and back alike, and 25 to 42 ms at ten flicks a second. The same holds on a card that gives out five pictures a second, because the pictures are read ahead. A thumb that outruns such a card sees the small picture from the grid first, and the sharp one about a second after it stops. Going back and forth between two photos that the card had not given out yet, both were sharp one second after the thumb arrived, and at every flick from then on.

Zoomed in to three times the size, 20 flicks at a time: a median of 40 to 43 ms and 54 ms at the slowest, with the large picture in the first frame every time, on and back and between two photos, on the fast card and on the slow one. At ten flicks a second on the slow card the picture that fills the phone came first, and the large one 0.6 s after the thumb stopped. The test that wrote the times, `testFlickTimes`, is in git at 8c6f5dc.

## Cards and cameras

Plug a USB card reader or a camera into the iPhone or iPad. It appears at the top of the Home screen by its name. iOS asks once for access to cameras and card readers. A drive that iOS shows only in Files has its name there too, on devices where AVFoundation lists drives. Tap it and choose the drive or a folder on it, or tap Choose Folder. The app reads the subfolders too. It remembers the folder and opens it by itself the next time the drive is plugged in, if iOS still lets it. Bookmarks to USB drives [often stop working](https://developer.apple.com/forums/thread/797469) once the drive was unplugged. Then the name leads to the choice again, and so does the open screen. This was not tried on a real drive yet.

- **Choosing.** A card opens in the same grid, with the same filters, viewer and undo. Tiles appear while the card is still being read, the newest photos first. Until the list is complete, tiles show the small picture that comes with it, and only a photo you open is read. With grouping off, the app reads a photo only when its tile comes into view or you open it, so a file that can’t be read shows its sign only then. With grouping on, it reads every photo once. A RAW with a JPEG or HEIF of the same name in the same folder is a pair, shown as two tiles unless you choose otherwise. Videos are single tiles with their length.
- **Importing.** Import copies the photos marked Yes into Photos in the order they were taken, with their files unchanged. While Photos takes one in, the next is copied from the card, so at most two are on the way at a time. Photos dates them by the camera’s clock, and a video by its own date. A pair with both files marked Yes becomes one photo with both inside. With one marked, only that file comes. The other can follow later as a second photo, because Photos can’t add a file to a photo it has. Once every marked photo is imported, Import moves from the bar to the filter panel. Afterwards you can add the photos to an album, which is named after their days unless you type another name, and clear their marks.
- **Guess Location.** Most cameras know no place, so their photos would be missing from the map and from their trip. Where your own photos and videos from around the same time say clearly where you were, the import sheet has a switch that gives the camera’s photos that place, and it says for how many and in which towns. It is off at first and stays as you leave it. A photo with a place of its own keeps it, the copied files stay unchanged, and everything happens on the device, without the network and without asking for your location. The journal of imports notes each guess, so that the other file of a pair gets the same place and no guess is used for the next one.
- **Interruptions.** Pull the cable, lock the phone, fill it up or close the app at any moment. The app says how many photos arrived, in the import sheet or, once that is closed, in the grid, and the next import goes on with the rest. A photo counts as imported only when the app has found it in the library. If the library later stops showing it, because it was deleted or hidden or because access is limited to some photos, the app asks before it imports the photo again.
- **Marks.** They stay when the card is gone, and the app recognises the card in another reader. Imported photos carry a badge and keep their Yes in the library. Clear Marks in the import sheet takes the marks of the files that are in the library, on the card and in the library alike, in one step for Undo. Clear All Marks on a card does the same for the photos that came from it. A file that did not arrive keeps its mark, and so does a pair marked as one photo of which only one file was imported.

Tiles and previews come from the JPEG inside a RAW, read in parts of at most 2 MB, so the app never loads a whole RAW to show it. The JPEG tile of a pair uses it too when it is at least 1400 pixels wide or high, after a look at the start of the JPEG file. Damage further inside that JPEG then shows only when you zoom in. It finds that JPEG in RAF, NEF, ARW, CR2, CR3, DNG, PEF, SRW and RW2. Zoom reads the JPEG beside the RAW, or the largest one inside it, and shows it up to 4096 pixels wide. In an X-T50 RAF that JPEG is 4416 pixels wide and not the full 7728. Other RAW types show only the small picture the camera hands out, and can be imported.

Two known limits:

- A camera that writes a backup to its second card shows each photo twice, and both can be imported.
- When a pair is in Photos as two photos and one of them is deleted there, its tile still says that it is in Photos. The import sheet offers the missing file again.

**Cameras on a cable.** The app reads every camera that iOS lists over USB, as a PTP or MTP camera or as a drive. When a camera says that it holds nothing, the app waits two seconds, opens it once more and only then believes it. The question mark beside “Card or Camera” opens a list of the USB setting for each maker, taken from their manuals in December 2026 (`CameraGuide.swift`). A camera that opens and shares nothing is told apart by its USB number, and the empty screen names its setting. Only an X-T50 was tried on a real cable so far.

- A Sony in MTP mode gives out its list in one piece after about a sixth of a second per photo: 65 seconds for 391 files, [measured by others](https://github.com/UbiquitousBear/shutter-bridge). The app waits up to 20 minutes for the first file and keeps the screen on, because iOS stops talking to cameras 30 seconds after the app leaves the screen. Once a part of a list has come, a minute of silence ends it.
- An iPhone or a locked camera opens by itself when it is unlocked.
- A few cameras can’t read from the middle of a file. Then the app copies the whole file to show it, and keeps the last three.
- PTP can’t say how large a file of more than 4 GB is. Such a copy counts as whole only when it is larger than the number the camera gave.
- Files that Photos can’t hold are counted and named in the import sheet, so nobody clears a card believing they are safe: CRM, R3D, NEV, BRAW, MXF, MTS, AVI, INSV, INSP, 360, OSV and ARQ. The small copies in Sony’s `M4ROOT/SUB` are left out.

An X-T50 needs two settings on the camera: CONNECTION MODE on USB CARD READER, and USB POWER SUPPLY/COMM SETTING on POWER SUPPLY OFF/COMM ON.

The app keeps a log of what it met: device names, permission and connection results, listing times, whether a list runs from old to new or back, how soon the newest photo was read, file counts by type, the first errors with their codes and reading speeds. It holds no pictures and no places. It is `Documents/card-log.txt` in the app, up to 512 KB. To copy it to the Mac over Wi-Fi while the reader uses the USB port:

```sh
xcrun devicectl device copy from --device <name> --domain-type appDataContainer \
  --domain-identifier <bundle identifier> --source Documents/card-log.txt --destination .
```

## Alex’s letter and tips

“About and Support” at the end of the Home screen holds the tips, the links to the website and the source, the licenses and the version. The tips are three App Store purchases, each paid once. A tip of any size unlocks colors, for fun, and nothing else. Tips are the only way to pay, because the app comes only from the App Store.

A short letter from Alex leads there too. The rule is the one of the Mac app:

- The first letter comes after five days with a Yes or No, and at least two weeks after the first of them.
- The next ones need five more such days and six weeks. They have Don’t Ask Again.
- A tip or Don’t Ask Again ends the letters. Finished tips stay in the purchase history (`SKIncludeConsumableInAppPurchaseHistory`), so a new install knows of them.
- The letter is chosen when a visit starts: at the start of the app, or on coming back after an hour. It opens a second after a quiet Home screen, never beside a card, an import or a message. Opening anything first leaves it for the next visit. It waits until the App Store has said whether someone tipped before.
- If the app ever asks for a rating, keep that a week away from a letter and never in the same visit.

The app shares the Mac app’s App Store record and its three tip products, so someone who tipped on the Mac isn’t asked again here. The two purchase tests find no products on the first run on a new simulator, and pass from the second run on. `POCKET_LETTER` (`first`, `again`) and `POCKET_TIPS` (`all`, `none`) show the letter and scripted prices in a test build.

**Colors.** Under the tips stand seven colors and the system’s picker for any other. They are dimmed until a tip. The choice changes the color of everything that can be tapped, except Yes, No and the gray text, and is saved on the device. `Accent.swift` takes only the hue and the strength of a color. Its four shades are as light as the lavender ones, so contrast is never lower than with lavender. A tip is found again through the purchase history, also after a reinstall or on another device, so there is no Restore Purchases. A tip left on the Mac still has to be tried with a real account. Once known, it is kept on the device. A refund takes nothing away there.

**Counts.** In the visit after the first Yes or No, Home asks once whether to share anonymous stats. A letter that is due then waits for the next visit. After Share the app sends five counts to `louppe-counts.alex-markin.com`, each at most once: the choice itself, the first mark, a mark on a later day within 30 days, the first import, album, share or deletion that finished whole, and the first camera or card. A request holds the count, `ios`, and a week. The switch is under About and Support. Only the App Store version sends: TestFlight, App Review and test builds never do (`Counts.swift`). `POCKET_COUNTS=1` shows the question in a test build.

## App Store release

The app is version 1.0 for iOS in the Mac app’s App Store Connect record, as a draft (Alex approved 26 December 2026). Every build has the Mac app’s bundle ID, `com.alexandermarkin.louppe`, so TestFlight and the App Store update a build that was installed by cable or Wi-Fi. Until 26 December 2026 the ID was `com.alexandermarkin.louppe.pocket.prototype`, which iOS treats as another app with its own marks.

- `Tools/archive.sh --check` builds the Release app unsigned under the Store ID and looks at what App Review looks at: name, version, permission texts, privacy manifest, icon, and that no test switch is left in it.
- `Tools/archive.sh` signs it and writes an .ipa. The build number is the number of commits. It never uploads, and it creates nothing in the developer team: the certificate and the profile must exist already.

To bring the prototype’s marks along on Alex’s own devices, copy its data container to the new app with `devicectl device copy` before anyone opens the new app.

The tips page also holds the privacy policy link that Apple asks for and the credit for the GeoNames place names.

## Run it in a simulator

You need Xcode 27.1 or newer and an iOS 26 or later simulator. It needs no team or account.

```sh
open Louppe.xcodeproj                  # choose a simulator, press Run
Tools/seed.sh <pictures folder> <udid> # optional: 648 test pictures, 512 of them one trip
```

`Tools/test.sh <udid> <card folder>` builds and runs every test on an iPhone, those in `Tools/pad-tests.txt` on an iPad, or only those named with `-only-testing:LouppeUITests/FlowTests`. `Tools/make-card.swift` makes the card folder. The simulator needs the pictures of `Tools/seed.sh`, and the script gives the app access to them. It fails when a test fails, when nothing ran, and when a test is skipped that `Tools/test-skips.txt` does not name for that kind of device. It writes the seconds of each test to `local.nosync/tests/<udid>.tsv`. `NOBUILD=1` runs what was built last, so two simulators can share one build and each take half of the suites. On a new simulator the two purchase tests fail the first time.

`Tools/make-project.py` rewrites the project file. `POCKET_FEW=1` makes Home show only one trip and one album in a debug or test build. `POCKET_GROUP=1` starts a debug or test build with grouping on, `keep` leaves it as the last run did, and without it grouping is off. `POCKET_SEPARATE=0` starts one with RAW and JPEG as one photo, and `keep` works the same. Simulators have no USB port, so tests set `POCKET_CHOOSE` to the folder that a tap on Choose Folder opens, and `POCKET_CARD` to a folder, and the app treats it as a card that is plugged in while the folder exists. `POCKET_CAMERA_ORDER` is for a real camera and asks iOS for its list in an order by date, 1 or -1. The log then says how the list ran. That code is only in the Debug and Testing configurations. Tests use Testing, which is optimised like Release. `Tools/calibrate` measures stacking against known scenes, in the test library or in real shoots that you describe in a manifest. `Tools/cloud-only.sh` marks simulator photos as iCloud-only. `DeleteFlowTests` adds photos and deletes them, so give it a simulator of its own. It never runs on a device. Tests cover what breaks silently and costs something: originals, marks and undo, imports, deletion, sharing, tips and the stats question. Layout, text sizes and speed are checked by looking.

## Run it on your iPhone

The project sets no team, so choose one to run it on a phone.

1. Connect the iPhone by cable and tap Trust. In Settings, Privacy & Security, turn on Developer Mode and restart when asked.
2. Open `Louppe.xcodeproj`. In Xcode’s Settings, Accounts, sign in with your Apple Account if it is not there.
3. Select the project, then the Louppe target, then Signing & Capabilities. Choose your team. Leave “Automatically manage signing” on. If Xcode says the bundle identifier is taken, add a word to its end.
4. Choose your iPhone at the top of the window and press Run. With a free account, iOS then asks you to trust the developer in Settings, General, VPN & Device Management.
5. Allow access to all photos. With selected photos only, the app cannot make albums.

An app signed with a free account stops opening after 7 days. Running it from Xcode again renews it.

**In the first ten minutes**, look at these, because no simulator can show them:

- Open a trip you know. Are its first and last days right, and is a flight day split at the right place?
- Scroll the grid with your usual thumb, resting now and then. No photo may open by itself.
- Turn grouping on and look through the stacks. Two subjects in one stack is the fault to note. Too many small stacks is the milder one.
- Choose “Show … Hidden” in the filter panel. Any real photo there is a mistake worth writing down.
- Note how long grouping takes the first time you turn it on, and whether the phone gets warm.

**To remove it**, delete the app from the Home Screen, which also deletes its picks. Albums you made stay in Photos until you delete them, and deleting an album keeps its photos. Turn Developer Mode off again in Settings if you do not need it.

## How it decides

- **Trips.** Home is the place with photos on the most different days within four months. A run of days more than 60 km from it is a trip, and a travel day gives the trip only the photos taken away from home. Days without places count when they hold at least four photos and three times the usual number. Up to two quiet days without places beside a trip belong to it. Names and time zones come from a list of 65,000 towns inside the app, because Apple’s geocoder needs the network.
- **Stacks.** They are made only while grouping is on. A camera burst is one stack. Other shots join when they show the same thing and are framed alike. The app adds the distance between their Vision feature prints to 1.5 times the distance between their layouts. The limit for that sum depends on the pause between the two shots: 1.02 up to two seconds, 0.59 after 20 seconds, 0.38 after a minute, 0.12 after four. A shot must pass against the latest shot in the stack, and against the first one with a limit 1.4 times as high. A longer pause always starts a new stack.
- **Hidden pictures.** iOS flags screenshots and screen recordings. A receipt needs a line that says “total” with an amount no smaller than the prices above it. A web picture is a PNG, GIF or WebP under 2,000 pixels with no camera, date or place inside. Everything else stays in the grid, including film scans, exports and photos from messages. Screenshots are gone at once. Receipts and web pictures leave the grid while the app reads the trip for the first time. Nothing on a card is hidden.
- **Decisions.** Yes, No and Unmarked, as in Louppe, kept in one file on the device with a second copy beside it. A damaged entry costs only itself, a damaged file is restored from the copy, and a failed save is repeated. Marks also carry Photos’ iCloud names, so that they can find their photos again on a new phone.

## What was measured

Vision’s feature prints do not work in the simulator, so the app uses a plain substitute there. Every stack count from a simulator describes that substitute, not a phone. The figures below come from a Mac, where Vision works.

The limits were set on 576 real shots from two cameras and checked on 505 others from different days. An AI agent labeled the scenes from contact sheets, before it saw any stacks, and left pairs that could go either way out of the count. Recall is the share of pairs from one scene that share a stack. Precision is the share of stacked pairs that belong together.

| Shots | Precision before | Precision now | Recall before | Recall now |
| --- | --- | --- | --- | --- |
| Real, used for the limits | 0.81 | 0.98 | 0.76 | 0.85 |
| Real, kept aside | 0.94 | 0.98 | 0.82 | 0.86 |
| Synthetic, 619 | 1.00 | 1.00 | 0.63 | 0.67 |

“Before” is one limit of 0.65 for the print and 0.20 for the layout, whatever the pause. It put different views of one forest or stream into one stack.

The weak spot is a quick turn to another subject in the same place. Tested with two crops from opposite sides of one picture, 43% join when the shots are 3 seconds apart and 21% when they are 10 seconds apart. It was 21% at any pause. Phone photos have hardly been tested: nearly all real shots came from a Nikon Z50 and a Fujifilm X-T50, and most were black and white.

## What a real product still needs

- **A run on a phone with a real library.** Vision, thumb, iCloud and speed all need one.
- **Downloads on request.** Louppe on the Mac asks before it downloads an original, and this should too.
- **Live Photos.** They show as stills, without their motion.
- **Sharing to Instagram.** The app stops at the album.
- **Sync with Louppe on the Mac**, and translations.

Place names: [GeoNames](https://www.geonames.org), CC BY 4.0.
