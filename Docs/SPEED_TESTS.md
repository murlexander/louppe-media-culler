# Repeatable speed tests

Run from the canonical `louppe/app` repository:

```sh
./Tests/run_speed_tests.sh
python3 Tests/compare_speed_results.py /private/tmp/louppe-speed-results.XXXXXX
```

The runner prints the actual output directory. Set a destination to retain or
compare runs:

```sh
LOUPPE_SPEED_OUTPUT=/private/tmp/louppe-speed-before ./Tests/run_speed_tests.sh
LOUPPE_SPEED_OUTPUT=/private/tmp/louppe-speed-after ./Tests/run_speed_tests.sh
python3 Tests/compare_speed_results.py /private/tmp/louppe-speed-after \
  --baseline /private/tmp/louppe-speed-before
```

Use the same machine, toolchain, power conditions and similar system load.
Run again before treating a small difference as an improvement. The comparison
prints missing workloads and does not count them as passes or zero-duration work.

## Configuration

| Variable | Default | Meaning |
| --- | --- | --- |
| `LOUPPE_SPEED_SIZES` | `1000,10000,100000` | Comma-separated item counts, 100–100,000 |
| `LOUPPE_SPEED_REPETITIONS` | `7` | Measured repetitions, 3–30, after one warmup |
| `LOUPPE_SPEED_OUTPUT` | Unique `/private/tmp` directory | JSON, console log and provenance |
| `LOUPPE_SPEED_FILTER` | `LouppeSpeed` | XCTest name regular expression |
| `LOUPPE_SPEED_RAW_FILE` | Unset; RAW test skips | Local RAW copied into a disposable directory before decoding |
| `LOUPPE_OPENING_FOLDERS` | Unset; opening-stage test skips | Colon-separated disposable folders for read-only complete opening-stage profiles |
| `LOUPPE_SPEED_RAW_FOLDER` | Unset; cold RAW Fit/100% rows skip | Folder of local RAWs, copied into a disposable directory before decoding |
| `LOUPPE_UNDO_CYCLES` | Test default | Whole-folder edit steps for the Undo retention row |
| `LOUPPE_RECOVERY_SIZES`, `LOUPPE_RECOVERY_ARMS` | Test defaults | Batch-recovery file counts and sort arms |
| `LOUPPE_EXPORT_PREVIEW_MEASURE`, `LOUPPE_EXPORT_PREVIEW_SAMPLES` | Unset; measurement skips | Opt-in offscreen 10k routing-preview measurement (debug suite) |

For a quick run:

```sh
LOUPPE_SPEED_SIZES=1000 LOUPPE_SPEED_REPETITIONS=3 ./Tests/run_speed_tests.sh
```

For a real RAW:

```sh
LOUPPE_SPEED_FILTER=LouppeSpeedRAWTests \
LOUPPE_SPEED_RAW_FILE=/path/to/photo.RAF ./Tests/run_speed_tests.sh
```

RAW runs read the supplied file, decode a disposable copy, then compare SHA-256
and the supplied file's identity. They never write beside the supplied file.
No private media or source filenames enter the JSON reports.

## Measurement contract

- Full Xcode, SwiftPM's default backend, release optimization, sequential
  tests. Results recorded before 15 December 2026 used the native backend;
  rerun the baseline rather than compare across backends.
  `-Xswiftc -DLOUPPE_TEST_SEAMS` compiles only the XCTest hooks; `DEBUG` is
  not defined. Those hooks include a few counters on measured paths, so this is
  still not an untouched shipping executable. The runner records exact
  toolchain, source checksums, Git HEAD and working-copy state.
- One warmup, then independent monotonic-clock samples; JSON retains every
  sample, median, nearest-rank p95, minimum and maximum. With seven samples,
  p95 is the largest observation, not a precise population-tail estimate.
- Model fixture creation and equivalence assertions remain outside measured
  loops. Sort-menu preparation is untimed and both measured variants use the
  same ascending direction. Media workload labels explicitly include pipeline
  initialization/drain; those end-to-end cases also include small assertions
  and disposable cache cleanup.
- Source decode means bypassing Louppe's memory/disk cache. Filesystem and OS
  decoder/resource caches are warm. No global cache flush or cold-storage claim.
  The legacy I/O scan uses 100/1,000 generated JPEGs; mounted opening/browsing
  extends to 10,000 files. 100k cases use synthetic metadata. Optional RAW+JPEG
  first-use fixtures clone a disposable copy of one camera RAW; these are warm
  local storage measurements, not independent captures or cold SD-card evidence.
- Gallery backlog diagnostics use the real isolated pipeline and mirror the
  view's completion dependency. They do not measure a mounted SwiftUI frame.
  Task-start admission does not guarantee private queue order. JSON latency
  rows exclude warmup; printed `MEDIA_*` arrays include it as their first value.
- Numeric regressions are comparisons, not hard CI limits. Correctness,
  source integrity, complete pairing membership, ordering, persistence and
  cache coalescing remain assertions. Ordinary `swift test` skips speed tests.

## Coverage

| Suite | Measured work |
| --- | --- |
| Scan | Exact ordered pairing, redundant-sort candidate, decision/star/color sorting and finite-bucket candidate |
| Session | Real rating/star mutations, sort changes, filters/groups, quality coverage, navigation |
| Persistence | Frozen capture, detached entry build, complete JSON formatting/round-trip, burst input allocation, exact/similar group distributions |
| I/O | Real JPEG scan, durable sidecar **and verified backup**, saved decision reopen and original-byte checks |
| Media | JPEG source/disk/memory paths, coalesced fanout, cancelled work, Gallery backlog and RAW dwell floor |
| Cue filtering | Cold/warm metadata and populated clipping switches, selection/grouping, controlled accepted-pair projection |
| Quality resource | Actual SessionStore evidence accumulation with Select All; process CPU and wall samples, linear probes and batched publications asserted |
| Optional RAW | Apple Default preview and histogram on a copied camera RAW, with source integrity checks |
| Opening | Complete discovery/pairing, metadata, identity checks, saved decisions and worker-derived preparation on supplied disposable folders |
| Large projection | Camera/lens distinct ranks, comparator equivalence, unrestricted and unchanged presentation reuse |
| Opening session view | Full offscreen `SessionView` during opening, per-batch metadata apply/layout/display at 500 and 5000 files, unchanged collection generations, approximate Ready handoff |
| Mounted large folders | Real 1k/10k generated JPEGs, Grid/Browser jumps to matching-revision pixels, native vertical wheel gates, process RSS and main-actor scheduling gaps |
| First use | Real RootView opening through matching-revision visible pixels, complete readiness and final current pixels; saved decisions and original bytes verified |
| Contention | Mounted navigation during production cues, fingerprint work and save activity; injected fingerprint delay is labelled separately |
| Review retention | Decision/star/color projection, Select All edits, Undo retained bytes and memory, batch recovery on disposable files |
| Media responsiveness | Info EXIF navigation with injected slow reads, live disk-thumbnail maintenance, cold RAW Fit/100% and idle drain, movie scan bridge |

Independent candidate implementations remain in tests for equivalence checks.
Production rows now exercise cached finite sorting, physical-pair preparation,
metadata-only burst capture, cancellable membership, compact snapshot encoding,
mounted Gallery publication and background RAW requests. Keep the adversarial
canonical-order guard: arbitrary input cannot be bucketed in raw array order.
The legacy mirrored Gallery rows retain the former await dependency for baseline
comparison; production-mounted rows measure realized surface/loading settlement,
not physical screen frames. New rows without saved baselines are measurements,
not before/after claims.

Mounted RSS is process-wide, sampled during the workload and after drain; it does
not isolate NSCache from view-owned images. Main-actor gaps measure scheduling
delay of a periodic task, not a frame-rate trace. Preserve raw samples and source
hashes when comparing candidates, including untracked production Swift files.

The first investigation and implementation acceptance list are in
[the performance review](Archive/2026-10-12/PERFORMANCE_REVIEW_2026-10-12.md). This suite complements
`run_performance_checks.sh`; it does not replace its 76 safety checks or native
UI, volume/provider, cancellation, and memory-budget acceptance tests.

The [implemented results](Archive/2026-10-12/PERFORMANCE_IMPLEMENTATION_2026-10-12.md) retain actual
production comparisons, final acceptance and remaining limits.

Quality-resource measurements inject immediate evidence and disable rest to isolate
scheduler/bookkeeping cost; they include task admission and the awaiting harness.
They exclude decode, fixture setup, UI rendering and the production duty cycle.
The separate [resource review](Archive/2026-10-12/QUALITY_CUE_RESOURCES_2026-10-12.md) documents
adaptive-rest tests, rejected pixel shortcuts and retained CPU experiments.

The [14 October cue-filter follow-up](Archive/2026-10-14/QUALITY_CUE_FILTER_PERFORMANCE_2026-10-14.md)
retains repeated switch, first-use and controlled arrival results. Clipping arrival
rows include 1 ms polling and the next-admission barrier; they exclude decode/rest.

## Feel tests

`Tests/run_feel_tests.sh` measures input to pixels and main-thread work per
frame. It drives the composed window (toolbar, Browser, Info, default sort,
clipping cues on) offscreen in an optimized build.

```sh
Tests/run_feel_tests.sh                       # build, then one quick round, about 2 minutes
LOUPPE_FEEL_PATHS=scroll Tests/run_feel_tests.sh   # one path, 10 to 40 seconds
LOUPPE_FEEL_MODE=full Tests/run_feel_tests.sh      # both folders, every path, about 10 minutes
Tests/run_feel_tests.sh build                 # print this checkout's test bundle
Tests/run_feel_tests.sh compare A.xctest B.xctest  # interleaved rounds of two builds
Tests/run_feel_tests.sh launch                # process start to window and to Ready
Tests/run_feel_tests.sh app A.xctest B.xctest # input in the whole running app, about 15 minutes
python3 Tests/compare_feel.py A B --changed   # read saved rounds again
```

`compare` runs prebuilt bundles from two worktrees in the order A B, B A, and so
on, for `LOUPPE_FEEL_ROUNDS` rounds (default 5). A row differs when the medians
are further apart than twice the larger spread, 3% and a small floor per unit,
and the rounds rarely overlap (rank-sum p of 0.01 or less). Five rounds a side is
the minimum. Rounds that started above a load average of 6 are dropped and
named with the busiest processes.

| Variable | Default | Meaning |
| --- | --- | --- |
| `LOUPPE_FEEL_PATHS` | Quick: all but `cull` and `pointer` | `open`, `scroll`, `pointer`, `step`, `zoom`, `mark`, `cull`, `filter`, `view` |
| `LOUPPE_FEEL_FOLDERS` | Quick: `archive`; full: both | `small` is 1,000 files, `archive` 17,000 in 650 folders, `exports` 1,000 JPEGs with an IPTC block (use it with `open`) |
| `LOUPPE_FEEL_OUTPUT` | New folder in `~/.louppe-perf/results` | JSON, log, load and busiest processes |
| `LOUPPE_FEEL_IMAGES` | Unset | Folder for layout check images, which cannot show Gallery's photo, and for 60 real window pictures of each held row. They slow the hold, so ignore that run's times |
| `LOUPPE_FEEL_MARKERS` | `0` | `1` mounts the tile marker views other tests use |

`Tests/make_feel_fixture.py` clones the folders into `~/.louppe-perf/feel` from
the camera files in `~/.louppe-perf`. The clones share disk blocks. The runner
holds `~/.louppe-perf/measure.lock` while it measures, removes the sidecars it
caused and fails if a fixture file changed.

What the rows mean:

- A time to pixels runs from the input's run-loop event to the Core Animation
  commit that first held them. "Longest main block" is the longest stretch
  between the main run loop waking and sleeping, including layout, SwiftUI
  updates, that commit and any wait inside them. Time Profiler leaves out the
  waits, so use `sample` when a row is longer than its trace. The row covers the wait after the action, so a trailing
  save counts.
- Every measured stretch is also a signpost (`Feel`, named like the row), so a
  Time Profiler trace can be read row by row.
- Scroll rows send 120 Hz trackpad events to the real scroll view. Work per
  frame is main-thread busy time between two events. Work per 1,000 pt is the
  steadiest scroll row. "From disk" starts with
  empty memory caches and thumbnails on disk. "From memory" preloads them.
- Pointer rows scroll from memory with events sent through the app to the tile
  under the pointer, so they include hit tests and what those cause.
- The 100% pan moves the clip view, because that view tracks a gesture in its
  own event loop. Search and filter rows set the store's filter as the controls
  do, without an open popover. Search includes its 50 ms typing delay.
- "Typing every N ms" types five letters into Filter's real search field. "Letter
  shown" runs from when a letter was due to the commit that shows it, so a letter
  that arrives during a list change counts as late. "Lists shown" counts the
  lists the Grid built, "work" all main-thread time until the tiles settle. The
  first 90 ms take also loads thumbnails, so read "tiles settled" at 140 ms.
- Held rows press the arrow every 33 ms ("30/s") and every 75 ms ("13/s"). Their
  peak memory is the largest footprint seen at a press. "Blank frames" counts the
  120 Hz refreshes that find no photo pixels in the last commit, "blank per step"
  the time between two presses without any.
- "Three quick next at 100%" rests until the neighbours' 100% recipes are ready,
  then presses Next three times, 120 ms apart. Time runs from the third press.
  "Third ready before" says whether that photo's recipe was prepared at rest.
- "No caches" has no metadata index or thumbnails. The Mac's file cache is
  warm, so this is not a first read from a card.
- RAW and JPEG XL rows run in `small` only.
- "Next still decoding" marks Yes while the next photo's decode runs, as in fast
  culling. "Decodes after it" counts full decodes from the mark on; a decode
  thrown away and repeated adds one.
- "After a jump" pauses 3 s, enough for the jump's five photos, then steps once.
  Its "decodes" count both. One per photo is six for next and eight for
  previous. More means the cache dropped a photo it still needed.
- "Tiles undecoded" (JPEG XL) jumps with every cache empty, so the photo, the
  next one and the tiles around them all decode at once.
- The window lies on the main screen, fully transparent and behind the others, so
  no row has vsync, GPU cost or display latency. A frame over 8.3 ms here will
  miss a 120 Hz frame on screen. A frame under it may still miss one. Bundles from
  before 26 December 2026 kept it beside every screen and are slow with a second
  screen attached.
- `launch` starts a separate bundle in the background with its own identifier
  and home folder. It reports when the window server lists a window, not when
  the window takes input. Louppe has no path that restores the last folder, so
  the folder rows use `-openFolder`.
- `app` drives the whole running app, with the scene, menus and `NSApp.run` that
  this window leaves out. `AppFeelDriver` sits inside the app behind
  `LOUPPE_TEST_SEAMS`, so it exists only in the bundles `build` makes. Each
  launch is a throwaway copy with its own identifier, home and settings. Its
  windows are invisible, it never becomes active, and it quits itself. Keys go
  through the app's event queue. A Grid click calls what the tile's button calls,
  because a mouse event could bring the app forward.
- `app` runs `small` (JPEG and RAW held) and `archive` (JPEG held) in the order
  of `compare`. Before the first round each app opens each folder once to fill
  its caches. The first take of every action is left out. Instructions (M is a
  million) count the main thread's own work and hardly change with the Mac's
  load. "0.1 to 1 s" after Yes covers the save, and after a step from rest
  Info's text and chart. "Yes during a save" presses a
  second Yes the moment the first one's save starts.
