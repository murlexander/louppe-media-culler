# App shell

Windows, menus, shortcuts, Settings, Welcome, languages, and the lock while a job runs.
Read this before changing `Sources/Louppe/App/`. Look and components are in
[Design.md](Design.md), tips, letter and usage counts in [APP_STORE.md](APP_STORE.md).

| Subject | Type |
| --- | --- |
| Scene, menus | `LouppeApp`, `SessionStoreOwner`, `SessionMenus`, `MenuShortcutColumns` |
| Phases, sheets, panels, drops | `RootView`, `WindowContentLayout`, `WindowSheetState` |
| Shortcuts | `ReviewShortcuts`, `CommandShortcuts`, `SessionView.handleKey` |
| Settings | `LouppeSettingsView` (window and tabs), `ReviewPreferencesSettingsView`, `AppearanceSettingsView`, `CameraQualityWarningsSettingsView`, `ReviewShortcutsSettingsView`, `PermissionsSettingsView`, `UpdaterSettingsView` |
| Languages | `L10n`, `LocalizedInterfaceModifier` |
| Running job | `SessionStore.progressFlow`, `ProgressPanelLayer` |
| Results and notices | `SessionStatusNotice`, `SessionStatusPanel` |

## What may watch the store

- The app scene must not observe `SessionStore`. It would draw the whole window a
  second time on every step and mark. `SessionStoreOwner` keeps the store and never
  publishes.
- Menus follow `SessionMenus`. A new menu item adds what it shows to
  `SessionMenuState`. Only its action reads the store.
- Toolbar buttons are drawn again only when their `ToolbarButtonLook` changes, so a
  button may show nothing that isn't in it. The same goes for `DrawnOnce` and the
  `Equatable` pickers.
- Values that change often have small publishers: `SaveActivity`, `GalleryActivity`,
  `QualityCuePublication`, the video clock.

## Shortcuts

- Who owns what is in [AGENTS.md](../AGENTS.md#invariants). A menu `.keyboardShortcut`
  would bypass the window and focus gates.
- The monitor belongs to the AppKit view in the live window. Don't move it into SwiftUI
  `@State` with `onAppear` and `onDisappear`, whose calls don't follow the window.
- A text field, a selection of text, a menu or a sheet keeps every key. A focused
  control keeps Space, Tab, Escape and arrows, also after these were changed. Leave
  VoiceOver, Fn and Help chords alone.
- Standard Mac commands and navigation with modifier keys can't be changed. One key may
  serve two actions only if they can never both apply. The same model checks recording,
  reset, saved keys and events.
- Both saved formats stay readable, and changing one action never drops another's keys.
  New actions: see [Map.md](Map.md#saved-shortcuts).
- Menus, Help, palette and tooltips read the same keys.
- `MenuShortcutColumns` shows keys in menus only while one is open and removes them
  right after. Left in place, they would act as real shortcuts.

## While a job runs

- A job is a `progressFlow` with one ID, which outlives its sheet. Its panel shows
  after 250 ms, so short jobs never flash. Jobs never show in a sheet.
- A job that didn't come from Info's pencil locks the window: content, toolbar, close
  button, drops, and every key without Command except Escape for an enabled ✕. AppKit
  monitors must check the lock themselves. It holds until the follow-up sheet is
  attached, or a click could slip through between two windows.
- Show a result, and speak it, only when the window has no sheet. A closing sheet would
  cover it or cut the speech off.
- A clean result closes by itself after 6 seconds, or with Esc. Rename and Organize show
  theirs through the refresh that follows and count from its end. The countdown waits
  under the pointer and the keyboard focus, and is off with VoiceOver.
- **Undo** in a result runs only while that job's own undo step is next. Check again in
  the same turn.
- Checks before files change stay in the setup sheet. If saving marks fails there, the
  job doesn't start. If it fails before an Undo, the step stays and an alert offers
  Retry.
- Move, Rename and Organize can't stop, so they show no ✕. Copy's ✕ asks first.

## Windows

- Welcome sizes itself to its content and scrolls only when the display is too small,
  Ready uses the display, and a size set by hand stays until the display changes.
- Use the real toolbar title for macOS 26's large corners. Never fake them with a mask.
  Ready must not use full-size content, or photos slide under the toolbar.
- `RootView` owns the one drop target and its errors. It also presents the sheets that
  must outlive a rescan. Dock and Finder opens go through the `public.folder` document
  type, so check those separately.
- If the window is missing, look at Settings and the Window menu before blaming saved
  state.

## Settings and Welcome

- Settings has three pages: General, Keyboard shortcuts and Permissions. Louppe draws
  their tabs itself (`SettingsTabs`), because macOS colors native ones with the packaged
  accent and never with the person's own. The window title names the page.
- Each page owns one grouped, scrolling form. Never put another form or scroll view
  inside a section.
- RAW display and decoder are only in Settings. Settings never starts a purchase.
- macOS draws focus rings, text selection and default alert buttons in the packaged
  purple, whatever accent the person picked. Keep the native ring.
- Welcome offers sources, with Help at the bottom right. The support letter and the
  usage question follow [one ask per
  launch](APP_STORE.md#support-letter-and-one-ask-per-launch).

## Languages

- Write whole English sentences through `L10n.text` with numbered slots. Never build
  one from pieces or add an English ending.
- `L10n.label` is only for fixed labels. Never pass it file names, text a person wrote,
  XMP values, paths, storage keys or IDs, because a translated ID would no longer match.
- Counts go through `L10n.plural` and every language's `Localizable.stringsdict`.
  Format other numbers with `L10n.number` before inserting them.
- Keep keys, slots and technical words the same in en, es, zh-Hans, hi, pt and ar.
  `python3 Scripts/check_localization_sources.py` finds missing ones.
- Traditional Chinese falls back to English, not to Simplified. Arabic is right to left.
  Shortcut signs stay left to right.
- The language is chosen at launch. Files, keys and storage don't depend on it. No
  native speaker has checked the translations.
- Parse fixed date formats with `Locale(identifier: "en_US_POSIX")`. Otherwise a
  12-hour clock setting returns nil.

## Check

- `Scripts/test.sh --gates` for keys, and
  `--filter 'Shortcut|Hotkey|Menu|ProgressLock|Localization|Preferences'`.
  `HotkeyTests` sends real events; a direct call of `handleKey` proves too little.
- Pictures in Arabic: `Scripts/capture_ui.sh --topic <name> --language ar <scenario>`.
