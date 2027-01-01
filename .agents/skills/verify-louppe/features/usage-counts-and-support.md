# Usage counts and support asks

Until answered, a glass panel at the bottom of the start screen asks whether to share six anonymous counts with Louppe (`opted_in`, `first_mark`, `second_day`, `first_finish`, `first_camera`, `first_photos`), with two equal buttons, **Share** and **Don’t Share**, and nothing blocked while it waits. Settings has the matching **Share anonymous stats** switch. A letter from Alex opens in a sheet on the start screen: at the first launch after updating to 1.16, then only for people who sort regularly (five sorting days, at least six weeks apart). It ends with **Leave a Tip…** in the App Store build, **Star on GitHub** and **Support Louppe** in the download. At most one of these asks, or the Store rating request, shows per launch.

## Sub-features

- `counts-consent` shows the Welcome panel (`FloatingStatusPanel`, centered 24 points above the bottom edge, with the question, one line of detail, a **What’s sent** link to the privacy page in the app language and the two buttons). The window reserves its height, so it covers no folder and stays clear of Help. It shows until answered there or in Settings, but not in a launch that already showed another ask.
- `counts-settings` is the Settings → Permissions switch; off until Share, on sends what already happened, off stops sending.
- `counts-events` records the first user Yes or No and a Yes or No on a later day 12 hours to 30 days after it, the first job that finishes cleanly, and the first use of a camera or card and of Apple Photos. It sends them only after `opted_in`, each once.
- `counts-no-send` never sends from debug or review builds, tests, captures or background launch checks. A background launch (`LOUPPE_BACKGROUND_LAUNCH=1`) also records no marks and doesn't classify the install, so `verify.sh` runs leave the counts alone.
- `support-letter` opens Alex's letter a second after launch on a quiet Welcome (no error, result, job or sheet). It never appears beside a job's result; sorting that makes it due waits for the next launch. Later letters have **Don’t Ask Again**; that or a Store tip ends them, and opening the Revolut page pauses them for a year. The usage-counts panel waits for a launch without a letter.
- `rating-gap` keeps Store rating requests at least 14 days apart. A request from before 1.16 has no stored date; the first 1.16 launch stores that launch as its date.

## How to get to it (user POV)

- The start screen, before or after opening a folder, until the choice is made.
- Settings → Permissions → Usage stats → Share anonymous stats.
- The start screen at launch, after updating to 1.16 or after enough days of sorting (the letter).

## Driving it with verify.sh

Preconditions:

- A free build lock. No network is used: tests inject the sender, and debug builds never send.

Tier B:

- **Rules.** Run `Scripts/test.sh --filter 'UsageCountsTests|SupportAsksTests|ReviewPromptPolicyTests'`. All pass: milestones, order and consent, payload, existing-install signals, no-send conditions, retry rules, the letter's sorting days, six-week gap, endings and quiet Welcome, one ask per launch and the 14-day gap.
- **Welcome panel.** Run `Scripts/capture_ui.sh --topic verify --pair welcome-usage-counts-fitted welcome-recent`, and `Scripts/capture_ui.sh --topic verify --language ar welcome-usage-counts-fitted` for RTL. Check the other languages for wrapping the same way.
- **Settings switch.** Run `Scripts/capture_ui.sh --topic verify --pair settings-usage-counts settings-permissions`.
- **Support letter.** Run `Scripts/capture_ui.sh --topic verify sheet-support-letter-116 sheet-support-letter sheet-support-letter-again sheet-support-letter-116-store sheet-support-letter-store sheet-support-letter-again-store`. Add `--language ar` for direction and `--language es` for the buttons' width.

Tier C (handover):

- **Live sheet.** `Scripts/capture_ui.sh --live --foreground --topic verify sheet-support-letter-116` shows the letter over a window in both appearances.

## Gotchas

- A test or capture store never records milestones or support-letter progress until the app's launch step runs, so a fixture must call `prepareForLaunch` itself.
- The Welcome panel disappears for the rest of a launch once any other ask has shown; start fresh to see it again.
- Never verify sending against the real endpoint from a debug build: it cannot send, by design.
