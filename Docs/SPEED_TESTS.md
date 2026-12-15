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
