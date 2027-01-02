# Settings

A user opens Settings with ⌘, and gets three pages. General holds review defaults, RAW display, the accent color, quality cues, capture bursts, updates and help; Keyboard shortcuts holds the key map and editor; Permissions shows what Louppe may use and takes it back: Apple Photos, Download from iCloud, Apple’s map, the anonymous counts, and folders, drives and cameras. Every choice applies at once and is remembered. The accent color changes selection, switches, main buttons and stars everywhere; Yes and No stay green and red.

## Sub-features

- `settings-pages` shows General, Keyboard shortcuts and Permissions as tabs whose selection has the accent color, each page one scrolling form.
- `settings-accent` picks an accent color in Appearance from five swatches or the color well; the interface repaints without a relaunch.
- `settings-accent-reset` returns to Louppe purple with the first swatch.
- `settings-accent-readable` adjusts a custom color's brightness per appearance, so white text on main buttons stays readable.
- `settings-shortcuts` reassigns a key and refreshes the keyboard map in place.
- `settings-permissions` shows Louppe’s access to Photos without asking for it, the Download from iCloud switch (also in the Apple Photos chooser), and buttons to the matching pages of System Settings.

## How to get to it (user POV)

- Louppe, then Settings…, or ⌘,.
- General, scrolled to Appearance, for the accent color: click a swatch, or the color well for the macOS color panel.
- The Keyboard shortcuts tab for key assignments.
- The Permissions tab for everything Louppe may use.

## Driving it with verify.sh

Preconditions:

- Tier A needs nothing. Tier B needs a free build lock. Tier C changes Alex's real preferences: note the accent first and restore it.

Tier A:

- **Stored choice.** Run `defaults read com.alexandermarkin.louppe appearance.accent`. A custom color prints three sRGB components between 0 and 1; Louppe purple prints that the key does not exist.

Tier B:

- **Default row.** Run `Scripts/capture_ui.sh --topic verify settings-general-appearance`. Appearance shows `Accent color`, five swatches with a white dot on the purple one, and a purple well.
- **Custom color.** Run `Scripts/capture_ui.sh --topic verify --accent 1F8A8A settings-general-appearance settings-shortcuts-used-key session-grid-selection`. The well is teal, the dot sits on the teal swatch, the chosen key and the active Sort button are teal. Repeat with `--accent E0B000`: mustard on light, the picked yellow on dark.

- **Permissions.** Run `Scripts/capture_ui.sh --topic verify settings-permissions settings-permissions-not-allowed 'sheet-photos-chooser*'`. The fixture library is made up, so no permission prompt appears.
- **Consent.** Run `Scripts/test.sh --filter 'PhotosNetworkSettingsTests|ReleaseUpgradeCompatibilityTests'`. Nothing downloads without a yes, and earlier answers carry over.

Tier C (handover):

- **Live change.** Choose Louppe, then Settings… through Accessibility (the helper has no comma key), pick a color in the color panel and run `verify.sh shot settings-accent`. Switches, checkboxes and the main window's selection change while the panel is open.
- **Reset.** Click the first swatch (`Louppe purple`), then run the Tier A command. The key is gone and the interface is purple.

## Gotchas

- Offscreen captures draw an inactive window: switches, checkboxes and main buttons are grey whatever the accent. Read the accent from drawn glyphs (the well, the chosen key, the Sort button), use `capture_ui.sh --live --foreground` during a handover, or run Tier C.
- `--accent` applies to the capture process only and saves nothing.
- The background launch shares the official app's preferences. A color picked during a run stays until Reset.
- Focus rings (the Filter search field), text selection, menu highlights and the focused Folders selection are drawn by macOS in the packaged purple, or in the system accent the user chose; they don't follow the custom color. In a capture they are blue, because the test host has no packaged accent.
