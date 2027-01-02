# The viewer

The viewer goes through the photos that the grid shows. The next photo comes in the same place, without a slide, at the same zoom and spot. So two similar photos are compared by going on and back. Judge any change here by how quickly the next photo is there.

- **Top.** The way back at the left. Undo, Share and Delete at the right.
- **Bottom.** A strip with one tick for each photo, the photo in view in the middle. A Yes stands higher and a No hangs lower. Ticks lie further apart where more than five minutes passed, and further still after five hours. Under it are No, the counter and Yes.
- **On its side,** the buttons stand at the right, and the photo takes the rest.
- **Videos** have Play, a line to move along and Mute. They play with sound, also in silent mode, and can be zoomed while they play. Mute holds for the next videos until the app starts anew. A video that is only in iCloud is downloaded after a tap on Play, and Stop ends that.

## Going through photos

All numbers are in `Views/Flow/FlowTouch.swift` and `Spin.swift`.

- **Swipe** the photo or the black around it: one photo, however long or fast the swipe is. Left goes on. A finger that rests for 0.2 seconds begins a new stroke.
- **Keep sliding slowly** and the finger takes hold of the wheel under the photo, 17 points for each photo.
- **Slide the strip** and the wheel turns at once. A tap on its right half goes on, and one on its left half goes back.
- **Let go while it is quick** and the wheel runs on, by at most 25 photos. A swipe across the photo never does that. A finger that lands anywhere stops it, and that touch marks nothing for 0.3 seconds. With Reduce Motion it never runs on.
- **Rest at an end** of the photo or the strip, and the photos run on slowly.
- **Trackpad and mouse.** Two fingers turn the wheel. One notch of a mouse wheel is one photo. Scrolling never marks and never closes the viewer.

At the first and the last photo the app says so.

## Marking

- **Tap No or Yes.** It marks and goes on, away from the photo you marked before: the rest of a stack first, then the next one. So whoever starts at the newest photo goes back in time. Tapping the lit button takes the mark away and stays.
- **Push.** After a slide, move up for Yes or down for No in the same touch, and lift. On the strip no slide is needed first. The photo stays, and shows what lifting will do. Moving back before you lift takes it away.
- **The bin.** A tap asks about the photo in view. Holding it takes the photo off the screen and goes on. See [Deleting](Grid.md#deleting).

What keeps a mark from going wrong:

- It goes only to the photo that was on the screen when the finger came down, or when the push began. A photo that came less than 0.18 seconds before a push does not count as seen, and the push is about the one before.
- Yes is 64 points above the place where the finger landed and No 48 below it. Where the screen ends sooner, less is enough, and never under 22 points. A push begins only after 24 points mainly up or down, because a thumb that slides draws an arc.
- A second finger, a turned device or a call ends a push without a mark. A hand that lay still on the screen before does not.
- A press within a tenth of a second after the photo changed marks nothing, and F and D held down mark one photo.
- A press that stops the wheel marks nothing.
- A touch that closes the viewer never marks, and one that changed a photo never closes it.

`LouppeTests/StrokeSimulation` plays strokes all over six screens. No slide at up to 35 degrees marked a photo. On the strip, a slide from about 40 degrees on can count as a push.

VoiceOver reads the strip as one adjustable element. The photo has Yes, No, Next, Previous, Undo and Back to Grid as actions.

## Closing

Slide straight down, or tap the arrow at the top left. The photo goes back into its tile as one picture (`Flight.swift`), and the grid answers from the first frame, so a tap on another tile opens that one at once. Where the filter hides the photo now, it shrinks and fades. With Reduce Motion the viewer only fades.

## Reading ahead

The viewer reads the photo in view, then five in the direction of travel and two behind, the nearest first (`Flow/Preloader.swift`). A photo further away stops being read. Until its picture is there, a photo shows the smaller one from the grid, never the photo before it.

Zoomed in past 1.3 times, the viewer keeps three large pictures, up to 4,096 pixels on the long side: the photo in view and its two neighbors. They go when you zoom out and when the app leaves the screen. An edited photo is read again.

In a simulator, with a test card of 46 photos, the next photo was on the screen 40 to 44 ms after the touch (median), and zoomed in to three times the size after 40 to 43 ms. The same held for a card that gave out only five pictures a second, because of the reading ahead. This was measured in December 2026 and not on a device.
