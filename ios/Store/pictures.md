# Store pictures to replace

All 132 pictures in the App Store draft show build 212 of 27 December 2026, and none of them shows the app as it is. Each of the six scenes is one capture per device, used in 11 languages, so a scene is 22 files. Delete this file and `store-shots.patch` once the new set is in the draft.

| Scene | Files | What is no longer true |
| --- | --- | --- |
| `03-sharp` | 22 of 22 | Two photos beside each other, the strip of a group and “Only This”. The app shows one photo at a time. Its caption, “See which one is sharp”, goes too. |
| `02-yes-no` | 22 of 22 | The bin at the top right is missing. The strip is now a wheel of ticks, and Yes and No are tinted glass. |
| `01-choose` | 22 of 22 | Headings for days, and the old row of filters. The dates now stand in the title, and the bar has “Delete” with a number. |
| `04-import` | 22 of 22 | Headings for days, and “All”, “Photos” and “Videos” beside Type. Type is now one menu. |
| `05-home` | 22 of 22 | The card is a row of its own. It is now a pill beside Choose Folder. Trips and Albums have headings that open, and Media Types is missing. |
| `06-album` | 22 of 22 | On iPhone the sheet is now of glass. On iPad the old grid stands behind it. |

The captures of 29 December in `raw/iphone/` and `raw/ipad/` are too old as well.

## Captures to take

One run takes all 16, eight on an iPhone 17 Pro (1206 × 2622) and eight on a 13-inch iPad Pro (2064 × 2752).

| Capture | Test in `StoreShots.swift` | What it shows |
| --- | --- | --- |
| `01-choose` | `test1TripAndHome` | The Toronto trip in the grid, with photos marked Yes and No |
| `02-yes-no` | `test1TripAndHome` | Photo 12 of Toronto in the viewer, marked Yes |
| `03-sharp` | `test2Zoom`, new | The sharp photo of the steps, zoomed in on the oak leaf |
| `04-import` | `test3Card` | The card X-T50 with picks and a video |
| `05-home` | `test1TripAndHome` | Home with the card, the trips and two albums |
| `06-album` | `test1TripAndHome` | The picks on iPhone, the album sheet on iPad |
| `07-map` | `test1TripAndHome`, new | The large map of trips |
| `08-video` | `test3Card`, new | The cat video while it plays |

`07-map` and `08-video` are additions that Alex has not approved. Without them, take both names out of `SCENES` in `compose.py`, and the set has 132 files again. With them it has 176. Apple takes up to ten per device.

## The run

The scripts are in `louppe/media-library/2026-12-27-mobile-store/`, which is not a repository, so their changes are kept here as a patch. The old scripts stop at “Two at once” and at “Done” in the album sheet, which are gone. The patch also has the three new captions in 11 languages, and lets `upload.py` replace a set that is exactly the old one. Its Swift compiles, but it has not run in a simulator yet. No native speaker has read the captions.

```sh
cd ~/Documents/code/louppe/media-library/2026-12-27-mobile-store
patch -p1 < ~/Documents/code/louppe/app/ios/Store/store-shots.patch
~/.push-worktrees/heavy --limit 40 /usr/bin/python3 scripts/capture.py --commit <sha>
mv exports/final exports/build-212
/usr/bin/python3 scripts/compose.py
for l in exports/final/*; do for d in iphone ipad; do /usr/bin/python3 ~/.claude/skills/app-store-screenshots/scripts/check_exports.py $l/$d --target $d || echo "FAILED $l $d"; done; done
```

Look at every capture before composing: the oak leaf is in view in `03-sharp`, the map has its tiles and pins in `07-map`, and the bar shows Pause in `08-video`. If one device fails, `--devices iphone` or `--devices ipad` repeats only that one. After Alex’s yes, `scripts/upload.py <tab id> --replace exports/build-212` puts the set into the draft.
