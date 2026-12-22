# Usage counts and support asks

Until answered, a glass panel at the bottom of the start screen asks whether to share three anonymous counts with Louppe (`opted_in`, `first_mark`, `second_day`), with two equal buttons, **Share** and **Don’t Share**, and nothing blocked while it waits. Settings has the matching **Share anonymous counts** switch. Once per install a clean finished job's result panel can carry a one-line support note: **Leave a Tip…** in the App Store build, **Star on GitHub** and **Support Louppe** in the download. At most one of these asks, or the Store rating request, shows per launch.

## Sub-features

- `counts-consent` shows the Welcome panel (`FloatingStatusPanel`, centered 24 points above the bottom edge, with the question, one line of detail, a **What’s sent** link to the privacy page in the app language and the two buttons). The window reserves its height, so it covers no folder and stays clear of Help. It shows until answered there or in Settings, but not in a launch that already showed another ask.
- `counts-settings` is the Settings → General switch; off until Share, on sends what already happened, off stops sending.
- `counts-events` records the first user Yes or No and a Yes or No on a later day 12 hours to 30 days after it, and sends them only after `opted_in`, each once.
- `counts-no-send` never sends from debug or review builds, tests, captures or background launch checks. A background launch (`LOUPPE_BACKGROUND_LAUNCH=1`) also records no marks and doesn't classify the install, so `verify.sh` runs leave the counts alone.
- `support-note` puts the note under a clean result panel's buttons once ever; the panel stays until closed while it shows, and closing the panel retires the note, which has no ✕ of its own. Its buttons are bordered with primary labels, readable on dark glass. In Arabic the note reads right-to-left although it starts with “Louppe”.
- `rating-gap` keeps Store rating requests at least 14 days apart. A request from before 1.16 has no stored date; the first 1.16 launch stores that launch as its date.

## How to get to it (user POV)

- The start screen, before or after opening a folder, until the choice is made.
- Settings → General → Usage counts → Share anonymous counts.
- A clean Copy, Move, Rename, Organize, Metadata (XMP) or Add to Album result panel, after enough finished jobs on enough days.

## Driving it with verify.sh

Preconditions:

- A free build lock. No network is used: tests inject the sender, and debug builds never send.

Tier B:

- **Rules.** Run `Scripts/test.sh --filter 'UsageCountsTests|SupportAsksTests|ReviewPromptPolicyTests'`. All pass: milestones, order and consent, payload, existing-install signals, no-send conditions, retry rules, the support note's thresholds and once-ever rule, one ask per launch and the 14-day gap.
- **Welcome panel.** Run `Scripts/capture_ui.sh --topic verify --pair welcome-usage-counts-fitted welcome-recent`, and `Scripts/capture_ui.sh --topic verify --language ar welcome-usage-counts-fitted` for RTL. Check the other languages for wrapping the same way.
- **Settings switch.** Run `Scripts/capture_ui.sh --topic verify --pair settings-usage-counts settings-general`.
- **Support note.** Run `Scripts/capture_ui.sh --topic verify --pair panel-export-complete-support panel-export-complete` and the same with `panel-export-complete-tip`. Offscreen captures draw the panel glass as a plain surface. Add `--language ar` for the note's direction and `--language es` for its stacked buttons.

Tier C (handover):

- **Live panel.** `Scripts/capture_ui.sh --live --foreground --topic verify panel-export-complete-tip panel-export-complete-support` shows the note on real glass in both appearances.

## Gotchas

- A test or capture store never records milestones or support-note progress until the app's launch step runs, so a fixture must call `prepareForLaunch` itself.
- The Welcome panel disappears for the rest of a launch once any other ask has shown; start fresh to see it again.
- Never verify sending against the real endpoint from a debug build: it cannot send, by design.
