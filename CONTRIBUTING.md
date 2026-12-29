# Contributing to Louppe

Fork this repository, work on a branch in your fork, and open a pull request
against `main`. Everything a build needs is here: source, tests, fixtures, tools
and instructions. You don't need the website, marketing files or signing keys.

Each app has its own folder and shares no code with the other.

## Mac

1. Install full Xcode with the current macOS SDK.
2. In `mac/`, run `Scripts/doctor.sh` to check your setup.
3. Read [mac/AGENTS.md](mac/AGENTS.md) before you change code. It holds the rules for file safety, design and tests.
4. Run `Scripts/test.sh --filter <regex>` for the suites you affected, then `Scripts/test.sh --gates`.

The [developer docs](mac/Docs/DEVELOPMENT.md) explain the scripts, the checks and
the architecture. Open work is in the [backlog](mac/BACKLOG.md).

## iPhone and iPad

1. Install Xcode 27.1 or newer, and open `ios/Louppe.xcodeproj`. The app itself runs on iOS 26.
2. Read [ios/README.md](ios/README.md) and [ios/AGENTS.md](ios/AGENTS.md) before you change code.
3. Run the tests with `ios/Tools/test.sh`. The README says what it needs.

## Pull requests

- Say what changed for the person using the app, and how you checked it. Add pictures for visible changes.
- Keep one change per pull request.
- The credential scan runs on every pull request. The Mac build and tests run only when the change affects the Mac app.
- Write to [Alex](mailto:a@alex-markin.com) about security problems and don't open a public issue. See [SECURITY.md](SECURITY.md).
