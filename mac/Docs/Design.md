# Design

Colors, forms, sheets, popovers and shared controls. Read this before any visible
change. Use native controls and system text styles. Look for a shared component before
building a layout that repeats.

## Color

- Colors never change: one background, `Color.appBackground`, with `Divider()` lines
  between regions. Grouped Form sections keep their system surfaces.
- There is one accent, `Color.louppeAccent` (global `.tint`): Louppe purple #9853A6
  unless the person picks another in Settings. Read it where it is drawn, or
  `louppeFilledAccent` under white ink. Never hard-code the purple or cache the accent
  in a `static let`. `LouppeAccentStore` is its one owner.
- `AccentDerivation` gives a picked color its dark and Increase Contrast variants, with
  the contrast the purple has. Keep the purple in `Palette.swift` and in the packaged
  `LouppeAccent` color the same.
- The accent means on, selected, active or the main action. Keep it off decoration and
  links. Never use blue chrome or `Color.accentColor`.
- Green and red mean yes and no in ratings and never follow the accent. Elsewhere they
  appear only as color labels, validation errors and audio meters.

## Forms, menus, popovers

- Settings and setup sheets use the native grouped Form: leading labels, trailing
  values, automatic pickers and toggles.
- Outside a grouped Form, a dropdown is a `Menu` with `.menuStyle(.button)` and
  `.buttonStyle(.borderless)`, as in `ArchiveBreadcrumbView`; put a choice inside it
  as an inline `Picker` or buttons. Never use `.pickerStyle(.menu)`,
  `.menuStyle(.borderedButton)` or `.menuStyle(.borderlessButton)`. The player bar's
  speed menu uses `.plain`, like the buttons beside it.
  `SourceConventionsTests` rejects them.
- Sort and Filter share one layout (`CompactToolbarPopover`): bold title, Reset beside
  it, compact rows, Dividers, 14-point margins, 340 points wide, no Done. Choices apply
  at once; Esc or a click outside closes. Keep real differences, such as checkboxes for
  several choices.
- A popover's content ends with `louppePopoverSurface()`, never `Color.appBackground`.
  Put it after padding and frame, or the arrow stays lighter than the body.

## Sheets, panels, results

- `SheetForm` has no fixed lines. A hairline shows under the header or above the
  actions only while content is scrolled there. The system's own edge effect draws it at
  rest too, so don't use it.
- Setup sheets use one grouped form. Result steps use `.fitted`. Don't use
  `presentationSizing(.fitted)`: on macOS 27 the window keeps its first height.
- The main action is at the trailing edge. Return runs it only where the code says so
  (`runsOnReturn`). Keep each operation's warnings and confirmations.
- Progress shows on `ProgressPanel`, and a clean result on `SessionStatusPanel`. A
  problem gets its sheet. Progress has no lines.
- Floating controls use `FloatingControlSurface`, one per group. It falls back to
  material before macOS 26 and to an opaque surface with Reduce Transparency. The glass
  is the system's own, without a tint: a dark one looked black. Text on it uses primary
  ink, because gray and purple fade over bright photos.

## Where controls go

- Sources and pins are on Welcome, lasting preferences in Settings, narrowing in Filter,
  and changes to a library in the File menu behind a confirmation.
- The review screen gets a permanent control only for something done with most photos.
  Every new bar, row or button there is on trial: name what is lost without it, with
  keyboard and VoiceOver in mind. If nothing, remove it. Don't repeat what a visible
  sidebar shows, and hide navigation when there is nowhere to go.
- No notice for something that went well or needs nothing from the person. A bar over the
  session is only for missing or unsaved photos. A finished job shows one short panel.
- No notices or bars above the photo in Gallery. A problem gets one line or one button
  above the zoom control.
- Ask for one permission per purpose, when it is first needed, and show it in Settings →
  Permissions, where it can be taken back.
- Apple Photos items look and zoom like files.
- Prefer the normal screen with disabled controls over a special small one.
- Panes side by side share one header height, so their lines meet. Info has no header
  row; its file name and decision lead.
- Check a layout with still photos, video, audio, panoramas, Photos badges and captions,
  in LTR and RTL, in narrow and wide windows, and with Increase Contrast, Reduce
  Transparency and Reduce Motion.
- Consistency means comparing each kind of control across all screens, not one screen
  with itself.
- There are no global tokens for spacing or type. `SourceConventionsTests` guards these
  rules.

## Shared components

| Use | For |
| --- | --- |
| `CompactToolbarPopover`, `PopoverScrollView`, `FullWidthDisclosureStyle` | Toolbar popovers, their scrolling rows, rows that open on a click anywhere |
| `SheetForm`, `LouppeSettingsForm`, `SheetActions`, `SheetCountRow` | Dialogs, one grouped form, their buttons, count rows |
| `OperationProgressContent`, `ProgressPanel`, `SessionStatusPanel`, `FloatingStatusPanel` | Running and finished jobs |
| `SourceOperationProblemSheet`, `SourceFileOperationOutcomeView` | Rename or Organize with problems |
| `StatusBanner` | Notices and warnings with their remedy |
| `RoundAccessoryButton`, `RoundCloseButton` | Small round buttons in panels. Over photos use native glass circles |
| `ValueMenu`, `LabeledReadout`, `ShortcutHint`, `settingsNumericFieldAppearance()` | Choosing a value, caption with value, keys, number fields |
| `LouppeToggleStyle` | Toggles with readable white ink |
| `NativeSearchField` | Search with native editing and input methods, without another key monitor |
| `AdaptiveControlLayout`, `ReorderableRows` | Buttons that stack when narrow, rows to drag |
| `ReviewEmptyState` | Nothing to show, with the way out |
| `MediaBadgeBackdrop`, `ReviewTileMetrics`, `ReviewCollectionMetrics` | Badges on photos, tile corners and outlines, Browser and Grid sizes |
| `WelcomeSourceRow`, `ArchiveNavigationHeader`, `PhotoPinView` | Rows on Welcome, folder header, a pin on the map |

## Check

`Scripts/test.sh --filter 'SourceConventions|Sheet|NativeSearch|ProgressLock|SourceOperationPanel'`
and [screenshots](DEVELOPMENT.md#screenshots), light and dark, next to the closest
existing pane (`--pair`).
