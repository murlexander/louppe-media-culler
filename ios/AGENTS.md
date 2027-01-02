# Louppe for iPhone and iPad: guidance for AI assistants

Read [README.md](README.md) for what the app does and how to run it, and the page in `Docs/` for the part you change. Those pages hold the rules and the numbers behind them, so change them with the code. The rules shared with the Mac app are in [../AGENTS.md](../AGENTS.md). The two apps share a name, an App Store record and no code.

## Entry points

| Task | Start at |
| --- | --- |
| Home | `Docs/Home.md`, `Louppe/Views/Home*.swift`, `Calendar*.swift`, `TripsScreen.swift` |
| Grid, holding a photo, filter | `Docs/Grid.md`, `Louppe/Views/Grid*.swift`, `Hold*.swift`, `FilterPanel.swift` |
| Viewer | `Docs/Viewer.md`, `Louppe/Views/ViewerScreen.swift`, and `Views/Flow/` for the thumb |
| Cards, cameras, import | `Docs/Cards.md`, `Louppe/Cards/` |
| Photos library, trips, deleting | `Louppe/Library/` |
| Marks, filters | `Louppe/Model/` |
| Tips and the five counts | `Louppe/Support/` |
| Store text and release steps | `Store/README.md` |
| Open work | [BACKLOG.md](../BACKLOG.md#iphone-and-ipad), one list for both apps |

`Tools/make-project.py` writes the Xcode project. Folders are synchronized, so a new file needs no change there.

## Rules that don't change without the owner's yes

- Nothing on a card or camera is ever written, renamed or deleted.
- A photo is deleted from Photos only by the user's own tap on a delete choice and iOS's own question. Deleting the cover of a burst deletes the whole burst, so any new way to delete goes through `Removal` in `Library/Deletion.swift`.
- Never run a delete test on a real device or a real library. `DeleteFlowTests` really deletes: simulators only.
- The network is used for tips, for the originals that iCloud holds of shared photos and of a video after a tap on Play, for Apple’s map on the Trips screen, and for the five counts after consent. Nothing else.
- No mark without intent. A tap that comes as tiles move belongs to the photo it was aimed at, and photos that arrive wait while a finger is down. Undo takes back every mark.
- No dependencies. Use the system's component or effect wherever one exists.
- No hidden failures: say what went wrong in plain words instead of falling back silently.

## How it should feel

- The grid behaves like the grid of Apple's Photos: oldest at the top, newest at the bottom, open at the bottom. When in doubt, look at what Photos does.
- Next and previous photo must be instant. Judge any change to the viewer by that first.
- Screens show no tips or how-to lines. Text reports a problem, a result or a consequence.
- Photos are judged on pure black. Buttons are round.

## Checks

- `Tools/test.sh <udid> <card folder>` builds and runs the tests. The README says how to make the test pictures and the card folder. Run an iPhone and an iPad mini before a release.
- Take pictures with `SHOTS=<folder>` and look at them in light and dark. No private pictures and no people in anything that is committed or published.
- If the sideways iPad test finds the app in a small window, iPadOS has remembered a shrunken window for that simulator. Delete `data/Library/SpringBoard/RecentAppLayouts.pb.lzfse` in the simulator's folder while it is off.
- Simulators have no USB port and no real iCloud originals. Say so when a change needs a real device.

## Releases

Builds are numbered by the count of commits and tagged `ios-v…`. The app never gets a GitHub release, because the latest one must stay the Mac app's. Uploading to TestFlight and submitting to the App Store each need the owner's yes.
