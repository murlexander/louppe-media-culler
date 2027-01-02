# Review

Gallery, Grid, Browser, Info, Filter, Sort, and how they take clicks, keys and touch.
Read this before changing `Sources/Louppe/Review/`. Colors, forms and shared controls
are in [Design.md](Design.md), shortcuts and the window in [App.md](App.md).

| Subject | Type |
| --- | --- |
| The window's layout, toolbar, keys | `SessionView` |
| Browser and Grid | `ReviewCollection`, `PersistentVerticalScroller` |
| One tile | `MediaTileView`, `MediaTileState`, `MediaTilePictures`, `MediaTileMenu` |
| Places of badges | `TileBadgeLayout` |
| The large photo | `GalleryView`, `FullImageView`, `ActualSizeImageView`, `PhotoZoomControl` |
| Info, Filter, Sort | `MetadataPanel`, `FilterView`, `SortView` |
| Touch | `DirectTouchClickActions` |

## Tiles

- A tile is one AppKit view. SwiftUI tiles cost two to three times as much per view
  switch and scroll. Only Play's glass, a playing video and an Apple Photos picture are
  hosted, for one photo, and go with it.
- A tile draws again only when its `MediaTileState` or its cues differ. It may show
  nothing that isn't in one of the two, or it would stay out of date.
- Tiles are reused. What belongs to one photo must end in `endPhoto`, and what belongs
  to its contents in `endPicture`. `TileRebindTests` and `MediaTileStateTests` check
  both.
- A menu and a VoiceOver element belong to the photo they were made for and never move
  to another. Actions refuse a photo whose revision changed.
- Badge drawings are shared pictures made once per appearance, scale and language.
  Compare settings as plain values: copies of `EnvironmentValues` share a cache and
  hide changes.
- Square tiles fit the whole photo. Badges must not cover each other or reach another
  tile, also on narrow portraits.
- Cue icons take no clicks. Names and values are in Info, and only for cues that match.

## Browser and Grid

- `ReviewCollection` is one vertical document with a few reused cells. Keep it lazy:
  only rows in view and one more exist, and drawing a selection catches only those.
- Marks, selection and the current photo update tiles directly and never rebuild the
  list. A new list reads `store.items` once.
- Following the current photo uses stable IDs, not positions. A click suppresses only
  the follow that it caused itself. A view scrolled by hand keeps its place.
- The document opts out of AppKit's responsive scrolling, because cells are made on the
  main actor and can't fill the area drawn ahead.
- The first mouse-up selects at once. Only the second click of a double-click opens.
  Exclusive SwiftUI gestures delay the selection.
- `GridPointerOrigin` decides once per mouse-down: a photo drags, a gap draws a
  selection, a control keeps its click.

## The scroller

Browser and Grid scroll vertically only, in every language direction.

- `PersistentVerticalScroller` keeps the native scroller with its own gutter. Never
  draw or subclass one; the former one stuttered under load.
- Hiding the horizontal scroller and turning off elasticity don't lock the axis. The
  bridge watches the clip and sets only X back to zero. Never fix sideways travel by
  clipping thumbnails or disabling scrolling.
- The Browser's column is 122 points wide and starts at the physical left, in Arabic
  too. Grid subtracts the gutter from its width.
- Keep the flexible outer view and the one extra point of height for short folders.
  Without both, the gutter is taken off twice and 17 points of sideways travel appear.
- Publish no scroll position to SwiftUI, and add no global event monitor.
- The month label beside the scroller (`ReviewCollectionKnobLabel`) watches the native
  scroller. It takes no clicks or focus and shows only in a Grid sorted by date.
- Test with real wheel and momentum events, short and long folders, Info open, a
  1,512-point window and RTL. Don't replace that with checks that the scroller is
  hidden.

## Gallery

- Zoom floats 16 points above the pane's bottom edge and never shrinks the photo. The
  photo and its clicks are clipped to the pane, so a pinch can't reach Browser or Info.
- A thumbnail may stand in for the preview. The small spinner stays until the real one
  is there. Its place is fixed, so nothing moves.
- A double-click goes to 100% at that point, or back to Fit. S goes to the center.
- Transport, Full Screen and Picture in Picture stay visible while a video plays.
- Speed and subtitles are buttons in the transport, not in Info. `MediaTracksPopUpButton`
  builds its menu as it opens: AVKit's subtitle choices from macOS 26.4, the file's own
  tracks before. AVKit undoes a subtitle choice that Louppe makes itself. Our “Subtitle
  tracks” entry is there only for a file whose languages AVKit leaves out.
- Info sits outside the switch between Gallery and Grid, so changing the view doesn't
  read its details again.

## Toolbar and Info

- The folder's toolbar item alone watches the status width. Kept in `SessionView`, it
  redraws the whole window a second time.
- Toolbar items never shrink. The status gives way first: the count, then the second
  line.
- Don't add spacers of your own. The Browser or Folders button and Info share one
  capsule.
- Show “No” and Mixed counts only when there are any. “Not saved” must stay readable.
- The window's native title stays hidden. Shown, it pushes the last buttons into the
  overflow menu at the smallest width.
- Info keeps the approved readout: aperture, shutter and ISO in the first row, then
  focal length, exposure compensation and white balance.
- “RAW” or “Preview” beside the histogram appears only for RAW photos, after the
  measurement.

## Filter and Sort

- `FilterView` only shows the choices. `PreparedPhotoFilter` ([Session](Session.md))
  decides which photos match.
- Filter narrows, Sort orders. Rules for cues and the burst interval are in Settings.
- Filter's sections run on every typed letter. Use counts that exist or one pass without
  copying items.
- A folder without media and a filter without matches are two different messages.

## Touch

- Direct touches reach gesture recognizers, not mouse overrides, event monitors or
  `sendEvent`. Add a touch-only recognizer (`allowedTouchTypes = .direct`,
  `buttonMask = 0`) beside the pointer code, on the view that is hit or a parent, never
  a transparent neighbour.
- A tap yields to scrolling (`isCancellableByScrollGesture`). Use the recognizer's
  modifier keys, not `NSApp.currentEvent`.
- One finger scrolls Browser and Grid and pans a photo. It never drags originals or
  draws a selection.
- Give custom targets 36 × 36 points without a larger sign. Grid's decision keeps 40.
- Every action by gesture, hover or modifier key also has a visible control or a menu
  item.
- Don't copy the expanding controls of Apple's talks with custom popovers, or assume
  that an API of a coming SDK exists.
- Don't set `NSIsTouchNative` or claim touch support from recognizer tests. That needs
  a Mac touch display or an iPad with Sidecar. [Apple's
  rules](https://developer.apple.com/documentation/technotes/tn3212-adopting-gesture-recognizers-for-sidecar-touch-support).

## Accessibility

- Every photo in view, its mark, selection and actions are reachable in reading order,
  also after scrolling, reuse and in RTL.
- Everything works from the keyboard, except in the system's own gestures. Text fields,
  menus and VoiceOver keep their keys.
- Say charts in words. Never show meaning by color alone: labels get their letter with
  Differentiate Without Color.
- Honor Increase Contrast, Reduce Motion and Reduce Transparency.
- Tests of the structure don't prove accessibility. VoiceOver, Voice Control and Switch
  Control stay [checks by hand](RELEASE_CHECKS.md#voiceover-and-keyboard).

## Check

- `Scripts/test.sh --gates` runs the scroll and key suites. Add
  `--filter 'Tile|Grid|Browser|Zoom|Filter|Selection'`.
- Layout: `Scripts/capture_ui.sh`, light and dark, and an installed copy with sideways
  and diagonal scrolling when the desktop is handed over.
- Speed: the `scroll`, `view`, `step` and `mark` paths of the [feel
  tests](SPEED_TESTS.md#feel-tests), before and after.
