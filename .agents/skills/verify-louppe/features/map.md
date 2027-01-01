# Map

A user sees the open folder's photos and videos where they were taken, selects a group of them, and narrows every view to one place.

## Sub-features

- `map-consent` says what Apple can see and offers Show Map the first time, and loads nothing before. Settings → Permissions withdraws it.
- `map-groups` gathers close photos into a group with a count that comes apart on zoom.
- `map-progress` draws a group's Yes, No and unmarked shares around it.
- `map-select` makes a clicked photo current, or selects a clicked group.
- `map-target` lets F, D, stars, labels and ⌘⌫ reach only the selection or a current photo in view. Off screen, the first press shows it.
- `map-area` filters all views to the visible area or to a Shift-dragged rectangle.
- `map-missing` counts items without a location and opens them in Grid. A notice names a current or selected one. After an interrupted location check it says Locations Not Checked and offers Rescan Folder.
- `map-offline` keeps photos in their places without Apple's map.

## How to get to it (user POV)

- The toolbar control's `Map` segment.
- Key M, View → Map, and Switch to Map in the Command Palette.
- Filter → Location.

## Driving it with verify.sh

Preconditions:

- A fresh launch. Its generated photos have no location, so it can show only the empty state.

Tier B:

- **Behavior.** Run `Scripts/test.sh --filter 'MapReviewTests|MapReviewTargetTests|MapReviewRuleTests|MapClusteringTests|PhotoPlacesTests'`. All pass. The tests contact Apple's map server with invented places.
- **Rendered views.** Run `Scripts/capture_ui.sh --topic verify-map 'session-map-*'`. Trip, photo, filter, progress, no locations, offline and first opening appear in light and dark.

Tier C (handover):

- **Empty state.** Run `verify.sh press m`, then `verify.sh shot map-empty`. The window says No Locations.

## Gotchas

- Offscreen captures lay a snapshot of Apple's map under the real pins. Map motion needs a live window.
- `map.showsAppleMaps.v1` in the app's defaults remembers Show Map. Delete it to see the first opening again.
