# Map

Photos on Apple's map (`ViewMode.map`, M). Read this before changing
`Sources/Louppe/Map/`.

| Subject | Type |
| --- | --- |
| Permission, located items, canvas | `MapReviewState` |
| Every MapKit call | `MapCanvas`, `MapCanvasView` |
| Groups per zoom step | `MapClusterLevel` |
| Coordinates, areas, the place filter | `GeoArea`, `PlaceFilter`, `PhotoPin` |
| What commands reach | `SessionStore.mapAdmitsAction()`, `mapHasTarget` |
| Open in Maps | `MapsLauncher` |

## Privacy

- No `MKMapView` may exist before **Show Map**, because fitting it tells Apple roughly
  where the photos were taken. Withdrawing the choice in Settings removes the canvas at
  once. **Show Map** is not the default button, so Return never contacts Apple.
- Coordinates stay in memory and in the disposable metadata index. Never write them to a
  sidecar, backup, log or XMP packet.
- **Open in Maps** calls Apple only on a click. Louppe does no geocoding.

## What a command reaches

- A mark or a move to the Trash reaches a selection made on purpose, or the current
  photo while its whole pin is in view. Nothing unseen may be marked or trashed.
  `mapAdmitsAction()` is the one gate, inside the marking and Clean Up commands and
  ahead of Share and Open With. If the photo is off screen, the command only brings it
  into view.
- A pin's menu and a Browser tile have photos of their own and need no gate. Clear All
  Decisions and Trash No keep their scope.
- Clicks, menus and VoiceOver actions look up the pin's photos when they run, and act
  only on those still the same and still visible.
- “In view” is judged where a running move will stop (`destination`), so marking in a
  steady rhythm skips no photo. A pan by the person clears it.

## Locations

- They come from the header read that opening does anyway. Never add a second pass.
  Together mode never reads a pair's JPEG for one.
- A fix marked void, or exactly 0,0, has no coordinate.
- `PlaceFilter` is an ordinary filter: not saved, not undoable, kept by Rescan. An area
  may cross the date line.

## Drawing

- Group the whole world once per zoom step, off the main thread. MapKit's own clustering
  regroups on the main thread while panning.
- Every group in the window has a pin. `maximumPins` limits only the margin around it.
- Reuse a pin only for exactly the same members. A mark redraws only the pins it
  touches: redrawing 125 took 6 ms per mark.
- Clicks come from a local event monitor, because recognizers beside MapKit's own lose a
  quick click on another pin.
- Choosing elsewhere moves the map only if the pin is hidden, and never changes the
  zoom. Map opens only at Ready and is never the starting view.

## Saved shortcuts

The map's key is saved in its own `mapBindings` field. Louppe 1.15 and 1.16 drop all
custom shortcuts if the older fields name an action they don't know. Give every later
action its own field too.

## Check

- `Scripts/test.sh --filter 'Map|PhotoPlaces'`. Speed:
  `LOUPPE_SPEED_FILTER=LouppeSpeedMapTests Tests/run_speed_tests.sh`
- MapKit stops moving and placing pins five seconds after a hidden window got its
  content. Longer tests call `MapTestWindow.wake()`.
- A hidden window can't draw the map itself. Captures put a snapshot under the live
  pins, so motion and the muted light map need a live check.
