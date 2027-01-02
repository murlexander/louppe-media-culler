# Architecture

What lies where, who owns which state, and the rules for every part. The page named
after a folder holds the rules for that folder.

## Folders in `Sources/Louppe/`

| Folder | Holds | Page |
| --- | --- | --- |
| `App/` | Scene, window phases, menus, shortcuts, Settings, Welcome, languages | [App.md](App.md) |
| `Session/` | `SessionStore`, items, marks, selection, sort and filter, saving | [Session.md](Session.md) |
| `Folders/` | Opening, scanning, pairing, pins, drives, folder tree | [Folders.md](Folders.md) |
| `Media/` | Decoding, caches, details, histograms, cues, video, audio | [Media.md](Media.md) |
| `Review/` | Gallery, Grid, Browser, Info, Filter, Sort | [Review.md](Review.md) |
| `Design/` | Colors and shared controls | [Design.md](Design.md) |
| `FileOperations/` | Journal, Clean Up, Rename, Organize, handing files to other apps | [FileOperations.md](FileOperations.md) |
| `Export/`, `XMP/` | Copy and Move to a folder, metadata files | [Export.md](Export.md) |
| `Photos/` | Apple Photos | [Photos.md](Photos.md) |
| `Cameras/` | Cameras on a cable | [Cameras.md](Cameras.md) |
| `Map/` | Map view | [Map.md](Map.md) |
| `Support/` | Tips, Alex's letter, rating request, usage counts | [APP_STORE.md](APP_STORE.md#optional-tips) |

`Sources/XMPBridge/` wraps Adobe's XMPCore ([integration](XMP_TOOLKIT_INTEGRATION.md)).
Tests mirror the folders in `Tests/LouppeTests/`. A new file goes into the folder of
its feature; SwiftPM finds it by itself.

## Who owns what

- One `SessionStore` (`@MainActor`) owns the open session. `LouppeApp` creates it and
  every view gets it. Commands live in extensions named `SessionStore+Subject`.
- Views read the store and call its functions. They set only what is shown: the view
  mode, an open sheet or popover, the filter and the sort. Items, marks, selection, undo
  and saving change only in `SessionStore` and its extensions.
- Parts with their own state: `SelectionState` (selection), `PreparedSessionIndex`
  (sort, filter, positions), `SessionPersistence` (sidecar and backup),
  `OpeningSessionState` (before Ready), `MapReviewState`, `ExportFlowOwner`,
  `VideoPlaybackController`.
- `activeFileOperation` decides which file job runs, `progressFlow` which one the
  window shows.
- App preferences are in `ReviewPreferences` and `UserDefaults`, never in a folder's
  sidecar.

## From disk to screen

1. `FolderOpening` takes the request and `SessionOpeningWorker` scans, pairs, reads
   details and restores marks, off the main actor.
2. The store publishes one complete result. `PreparedSessionIndex` sorts, filters and
   groups it into `visibleIndices`.
3. `ReviewCollection` makes tiles for what is in view and `FullImageView` the large
   photo. Both ask the pipelines in `Media/`.
4. A mark changes the file's shared record, publishes once, updates counts and the tiles
   it touches, and is saved shortly after.

## The main actor

- It owns what the person sees, takes snapshots and applies results. Scans, decoding,
  hashing, encoding and file loops run elsewhere. Never wait for them with a semaphore.
- A worker gets values, not the store. Before its result is used, check that the scan,
  generation and revision are still the same.
- A worker holds its own access to the folder until it has really stopped, also after a
  cancel.
- Bound every queue, cache and number of tasks. Never start one task per photo.
- Publish once per action: a step in Gallery is one. Progress publishes at most every
  100 ms.
- Measure before and after when you touch a path that runs per photo, per key or per
  frame ([speed tests](SPEED_TESTS.md)). An odd-looking path may be a measured one: read
  the comment there and the page first.
