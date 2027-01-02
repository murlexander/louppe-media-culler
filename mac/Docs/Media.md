# Media

Decoding, thumbnails, previews, 100% tiles, details in files, histograms, quality cues,
video and audio. Read this before changing `Sources/Louppe/Media/`. Limits and waiting
times are constants in the code.

| Subject | Type |
| --- | --- |
| Thumbnails and Fit previews | `ImagePipeline`, `DecodedImageCache` |
| JPEG through the Mac's own decoder | `JPEGDecoder` |
| 100% and zoomed tiles | `HighResolutionImagePipeline`, `ZoomViewport` |
| RAW rendering and the engine's lock | `RawImageRendering`, `RawDisplay`, `RAWEngine` |
| Exif and scan details | `MetadataExtractor`, `ShortJPEGHeader`, `ShortRAWRead`, `NativeMediaHeaderRead`, `MovieCameraDetailsReader` |
| Histogram, clipping, focus peaking | `HistogramPipeline`, `RawHistogramPipeline`, `ClippingPreviewPipeline`, `FocusPeaking` |
| Quality cues | `CameraQualityWarnings`, `QualityCueAnalysis`, `QualityCueEvidenceCache` |
| Exact, similar and burst groups | `DuplicateBurstAnalysis` |
| Video, audio, text | `VideoPlaybackController`, `AudioLevelPipeline`, `TextPreviewLoader` |

## Which file do these pixels belong to

- Every cache and late result follows `PhotoItem.contentRevision`. `PhotoItem.id`
  survives a rescan and says nothing about the contents. Display mode, decoder and size
  tier are in the key as well.
- Check `MediaSourceRevision` before and after reading. It ignores the inode change
  time, which opening a file in another app changes. If the file changed, offer Rescan.
- A hit in memory reads nothing. Keep disk lookups out of `ImagePipeline.cacheKey`,
  because tiles ask for it while scrolling.
- Disk thumbnails are keyed by exact path and identity, with the volume's UUID in place
  of its device number. A date alone never proves that old pixels fit a scanned file.
  Replace a damaged entry by decoding again.
- `FullImageView` shows a picture only for the current revision, mode and decoder. Keep
  that one view for all photos; an `.id(item.id)` would lose the zoom position.

## Lanes and cancelling

- Each kind of work has its own small queue. Equal requests join. A waiter that leaves
  takes only itself away, and the last one cancels queued work.
- A running decode can't be stopped. It keeps its lane and folder access until it ends,
  and its late result is matched by operation, so it can't answer or fill the cache for
  a newer request.
- The photo on screen goes first. Joining it raises a neighbour's decode. Neighbours
  hold at most one lane per pipeline. Grid prepares no Fit previews ahead.
- Show pixels before writing them to disk. Drop optional writes when the queue is full.
- Closing to Welcome empties previews, recipes and tiles, and a decode that ends later
  stays out of the cache.

## Thumbnails and Fit

- `ImagePipeline.decodeImage` tries the embedded preview first and decodes the photo if
  that is too small (about 160 pixels). Without that fallback, pictures look blocky.
  For Fit, a preview must reach 90% of 4,096 pixels, or of the photo if that is smaller,
  also when the request itself is smaller.
- A Fit preview ends as an IOSurface in the photo's own color space. Any other bitmap
  makes Core Animation convert it while the main thread waits. Never convert to the
  display's space: histogram, clipping and peaking read these pixels.
- The size of a Fit decode depends on the largest display, never on the window, Browser
  or Info, or each resize would decode again. Only formats with a measured gain leave
  the 4,096-pixel request.
- `JPEGDecoder` paints gray and RGB-coded files in wrong colors and reports no error.
  Only the headers listed in `JPEGDecoder.Frame` may use it, because their results were
  compared. Everything else, and every error, goes to ImageIO. So does the color space,
  always. It halves color in both directions, so a 4:4:4 photo shown above half its size
  goes to ImageIO too.
- Each photo gets its own decoder session. A kept one saves 3 ms and holds up to 60 MB.
- Full-size JPEGs shrink on the GPU from a thumbnail of their own size. A plain decode
  is 30 ms faster and leaves up to 350 MB of heap. HEIC got slower this way.
- `DecodedImageCache` holds Fit previews and, in a second one, thumbnails. It replaced
  `NSCache`, which kept old photos after a jump and dropped the new ones. The photo on
  screen is never the one to go. Under memory pressure one preview and 200 thumbnails stay.
- An isolated step asks for its preview at the key press (`SessionStore.requestStep`),
  before the redraw. Its size, mode, decoder and priority must be the view's, or the
  photo decodes twice.
- A new neighbour window joins the current photo's decode before the old window cancels,
  or that decode is thrown away.

JPEG XL decodes the whole image on many threads, so:

- Its thumbnails wait in their own lane while Gallery loads a photo, and its 100% recipe
  is built ahead only after 100% was used once.
- `JPEGXLHeaderPreview` shows the camera's small Exif picture meanwhile. It never
  decodes the photo, and it shows nothing if size, orientation or colors don't match.
  Thumbnails never wait for it, and it is used in Fit and phone size only.

## 100% and zoom

- One source pixel is one screen pixel. Draw visible tiles first, then one ring. Never
  decode a whole 45 to 100 MP bitmap for this view. The tiles share 128 MiB.
- The recipe for the photo in Fit is built 500 ms after its full preview shows, so
  photos passed quickly never decode whole.
- A recipe holds no pixels for a RAW, and the whole decoded photo for other formats.
  Four are kept, and a fifth only if all fit in 1 GB.
- Retire a departing source before reporting that tiles are idle, and a tile's request
  when it leaves the ring. Otherwise a late layout call restarts it, or an old failure
  hides a new tile.
- Zooming uses `NSScrollView` and gesture recognizers, never `beginGesture` or
  `endGesture`. Position lives in `ActualSizeViewport` and isn't published while
  scrolling.
- Below 100% a RAW is drawn with the same settings as its tiles.

## RAW

- Apple's RAW engine crashes when two threads change its list of open files. Call
  `RAWEngine.properties` before anything else ImageIO does with a file that may be a
  RAW. A read that waited 2 s goes ahead, so a dead drive can't stop other folders.
- A failed render says so and offers **Use Preview**. Never swap in another decoder or
  the preview silently, or retry RAW 9 on the CPU.
- Labels tell what is on screen: Preview while any visible tile is still a preview.
- Match RAW 9 by its identifiers. Don't link its new symbols, because the app still runs
  on macOS 14.
- The RAW histogram is measured in linear light from the demosaiced photo. It can't
  drive the clipping overlay, which wouldn't line up with the picture.

## Reading details

- The scan reads each file once. Filters, sorts, Info and the map reuse that.
- A change to how details are read needs a higher `MetadataExtractor.archiveSchemaVersion`.
  Otherwise folders already in the index keep the old values.
- `ShortJPEGHeader` and `ShortRAWRead` read the camera's own Exif directly, because
  ImageIO reads far more and waits on process-wide locks. They must give what ImageIO
  gives. Anything unusual takes the whole ImageIO read; the conditions are beside the
  code. Add a maker only after comparing its files.
- An exact shutter value wins over ImageIO's rounded one. ISO 65535 means the real one
  is elsewhere.
- A photo's date is the clock time in its file, read in the Mac's zone. The offset is
  only shown, because ImageIO leaves it out for some RAWs and a RAW would part from its
  JPEG. Guessed dates say “estimated”.
- Fuji film simulation comes from the primary file. A missing one and an unknown one
  stay different.
- `MovieCameraDetailsReader` reads what the camera wrote into a movie, after AVFoundation
  and as a bounded read of its own. If it doesn't answer or can't read the file, the movie
  opens without these facts and stays out of the index, so the next opening asks again.
  Model, lens, aperture, shutter, ISO and film simulation go into the properties photos
  use, so filters, sorts, search, Rename and Organize need no movie code. Quality cues and
  bursts stay for photos only.
- `VideoDetails` (focal length, white balance, profile, color, bit rate, sound) is read
  only when Info opens and is never stored.
- `NativeMediaHeaderRead` runs every `AVURLAsset` read of the scan. AVFoundation
  ignores cancellation, so it stops waiting, cancels the load, and lets go of the asset
  on its own queue. An asset dropped on a scan worker can block it for as long as the
  drive does. After four abandoned reads, new ones report “unavailable”.

## Histogram, clipping, peaking

- Undo premultiplied alpha before measuring, for opaque pixels too. Skipping it there
  made images with transparency 10 to 13% slower.
- The overlay uses the histogram's thresholds. Fully transparent pixels don't count.
- Focus peaking uses stock Core Image filters on the pixels already on screen, never on
  the thumbnail. While off, it has no task and no context. At 100% it is drawn into the
  tiles, so seams match.

## Quality cues

- The walk through a folder estimates from thumbnails and starts no Fit, RAW or
  1,024-pixel decode. The photo on screen is measured exactly. An estimate never
  replaces an exact result.
- It rests while someone scrolls or steps, but two photos always get through. Don't move
  its decodes to `.background`: on a busy Mac only 2 of 60 photos were done in 40 s,
  and a tile that joins such a decode waits with it.
- Store counts, not verdicts, so that changing a threshold decodes nothing.
- Pause lasts until Resume. File work, pairing, replaced items and Close end a walk,
  which keeps its folder access until its worker has stopped.
- In Gallery a JPEG XL photo is measured only from the Fit preview that Gallery has or
  is decoding. The cues start no decode of their own there.
- Results publish once per batch on `QualityCuePublication`. The store publishes only
  if a cue filter changes what is visible.
- High ISO is a clue from the details, not measured noise.

## Exact, similar and burst groups

- Grouping starts only when asked. Results stay in memory. It never marks, moves or
  uploads anything.
- Exact means SHA-256 of the whole file, with the identity checked before and after.
  Everything visual is called **Likely Similar**.
- Bursts use capture dates only. Photos without one stay out, and dates taken from the
  file system say so.
- Compare one photo per group. All pairs took 6 s for 4,000 items, one per group 0.02 s.
- A late result can't switch the view after the person moved on.

## Video, audio, text

- One `AVPlayer` serves Gallery and Grid. Only the timeline, meters and waveform watch
  `VideoPlaybackController.clock`. Their changing text lies over a placeholder of fixed
  size, or SwiftUI lays out the whole window 20 times a second.
- Never make a first frame on the main actor or in a view body.
- Meters and waveform measure one enabled default track and never mix channels or change
  what plays. Other tracks count as alternatives only if the file says so. While one of
  them may be playing, the meters say that they cover the default track. Otherwise they
  are unavailable.
- Files whose length the scan couldn't read have their own queues, so one that hangs
  can't hold up the rest.
- `TextPreviewLoader` reads only the current document, at most 1 MiB, and loads nothing
  from the network. Text never enters image decoding.

## Check

- `Scripts/test.sh --filter 'Image|JPEG|Raw|RAW|Histogram|PixelLayer|Media|Movie|Quality|Burst|Header|Cache|Audi|Video|TextPreview'`
- Check a change against photos from many makers and formats, damaged files too, and
  report per format. One camera's files hide most faults.
- Speed: the `step`, `zoom` and `scroll` paths of the [feel
  tests](SPEED_TESTS.md#feel-tests), before and after. Give a real RAW with
  `LOUPPE_SPEED_RAW_FILE`.
