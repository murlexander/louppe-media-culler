import AVKit
import SwiftUI

/// A pull-down that shows a symbol and builds its menu as it opens. From
/// macOS 26.4, AVKit supplies the subtitle choices, generated ones included.
struct MediaTracksPopUpButton: NSViewRepresentable {
    let player: AVPlayer
    let item: AVPlayerItem?
    let options: MediaTrackOptionsResult?
    let isAudio: Bool
    /// A new value redraws the button after the item's choice changed.
    let generation: UInt64
    let retry: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSPopUpButton { context.coordinator.makeButton() }

    func updateNSView(_ button: NSPopUpButton, context: Context) { context.coordinator.update(to: self) }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSPopUpButton, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: CGSize(width: 36, height: 36))
    }

    @MainActor
    final class Coordinator: NSObject, NSMenuDelegate {
        private var source: MediaTracksPopUpButton
        private var systemMenu: AnyObject?
        private weak var button: NSPopUpButton?

        init(_ source: MediaTracksPopUpButton) {
            self.source = source
            super.init()
            if #available(macOS 26.4, *) {
                let controller = AVLegibleMediaOptionsMenuController(player: source.player)
                controller.delegate = self
                systemMenu = controller
            }
        }

        /// A sound file has no picture to put them on.
        private var subtitles: AVMediaSelectionGroup? {
            guard !source.isAudio, case .loaded(let group?, _) = source.options, !group.options.isEmpty else { return nil }
            return group
        }

        /// Only a real choice: one audio track needs no menu.
        private var audio: AVMediaSelectionGroup? {
            guard case .loaded(_, let group?) = source.options, group.options.count > 1 else { return nil }
            return group
        }

        private var loadingFailed: Bool {
            if case .failed = source.options { return true }
            return false
        }

        func makeButton() -> NSPopUpButton {
            let button = ClickWithoutFocusPopUpButton(frame: .zero, pullsDown: true)
            button.isBordered = false
            button.imagePosition = .imageOnly
            (button.cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
            // A pull-down shows its first item on the button.
            button.addItem(withTitle: "")
            button.menu?.delegate = self
            self.button = button
            refresh()
            return button
        }

        func update(to source: MediaTracksPopUpButton) {
            self.source = source
            if #available(macOS 26.4, *), let controller = systemMenu as? AVLegibleMediaOptionsMenuController,
               controller.player !== source.player {
                controller.player = source.player
            }
            refresh()
        }

        private func refresh() {
            guard let button, let face = button.item(at: 0) else { return }
            let label = source.isAudio ? L10n.text("Audio track")
                : audio == nil ? L10n.text("Subtitles") : L10n.text("Subtitles and audio")
            let shown = shownSubtitles
            let symbol = source.isAudio ? "waveform" : shown == nil ? "captions.bubble" : "captions.bubble.fill"
            face.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            face.title = source.isAudio
                ? audio.flatMap { source.item?.currentMediaSelection.selectedMediaOption(in: $0)?.displayName } ?? ""
                : shown ?? L10n.text("Off")
            button.contentTintColor = shown == nil ? .labelColor : .louppeAccentColor
            button.toolTip = label
            button.setAccessibilityLabel(label)
            button.setAccessibilityValue(face.title)
            button.isEnabled = source.item != nil
                && (systemOffersSubtitles || subtitles != nil || audio != nil || loadingFailed)
        }

        /// The chosen subtitles' name. Forced ones appear by themselves and don't count as on.
        private var shownSubtitles: String? {
            guard let subtitles,
                  let option = source.item?.currentMediaSelection.selectedMediaOption(in: subtitles),
                  !option.hasMediaCharacteristic(.containsOnlyForcedSubtitles) else { return nil }
            return option.displayName
        }

        private var systemOffersSubtitles: Bool {
            guard !source.isAudio, #available(macOS 26.4, *),
                  let controller = systemMenu as? AVLegibleMediaOptionsMenuController else { return false }
            return controller.menuState.enabled.boolValue
        }

        // MARK: - Menu

        /// Item 0 stays: it is the button's own face.
        func menuNeedsUpdate(_ menu: NSMenu) {
            while menu.numberOfItems > 1 { menu.removeItem(at: 1) }
            menu.autoenablesItems = true
            guard let item = source.item, item === source.player.currentItem else { return }
            if loadingFailed {
                menu.addItem(withTitle: L10n.text("Couldn't load audio and subtitle options."), action: nil, keyEquivalent: "")
                menu.addItem(withTitle: L10n.text("Try Again"), action: #selector(tryAgain), keyEquivalent: "").target = self
                return
            }
            let entries = subtitleEntries(for: item)
            if let audio {
                if !entries.isEmpty {
                    menu.addItem(.sectionHeader(title: L10n.text("Subtitles")))
                    entries.forEach(menu.addItem)
                    menu.addItem(.separator())
                }
                menu.addItem(.sectionHeader(title: L10n.text("Audio")))
                tracks(in: audio, of: item).forEach(menu.addItem)
            } else {
                entries.forEach(menu.addItem)
            }
        }

        private func subtitleEntries(for item: AVPlayerItem) -> [NSMenuItem] {
            let system = systemSubtitleEntries()
            guard let subtitles else { return system }
            let tracks = tracks(in: subtitles, of: item)
            guard !system.isEmpty else { return tracks }
            // AVKit can offer only On, Off and styles for a local file. Keep
            // every language in it reachable when that happens.
            func titles(_ entries: [NSMenuItem]) -> [String] {
                entries.flatMap { [normalized($0.title)] + titles($0.submenu?.items ?? []) }
            }
            func normalized(_ title: String) -> String {
                title.replacingOccurrences(of: "\u{FFFC}", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
            }
            let languages = choices(in: subtitles).map { normalized($0.displayName) }
            guard !Set(titles(system)).isSuperset(of: languages) else { return system }
            let entry = NSMenuItem(title: L10n.text("Subtitle tracks"), action: nil, keyEquivalent: "")
            entry.submenu = NSMenu()
            tracks.forEach { entry.submenu?.addItem($0) }
            return system + [entry]
        }

        private func systemSubtitleEntries() -> [NSMenuItem] {
            guard !source.isAudio, #available(macOS 26.4, *),
                  let menu = (systemMenu as? AVLegibleMediaOptionsMenuController)?.menu(contents: .legible) else { return [] }
            let entries = menu.items
            button?.menu?.autoenablesItems = menu.autoenablesItems
            menu.removeAllItems()
            return entries
        }

        private func choices(in group: AVMediaSelectionGroup) -> [AVMediaSelectionOption] {
            group.options.filter { !$0.hasMediaCharacteristic(.containsOnlyForcedSubtitles) }
        }

        private func tracks(in group: AVMediaSelectionGroup, of item: AVPlayerItem) -> [NSMenuItem] {
            let selection = item.currentMediaSelection
            let automatic = selection.mediaSelectionCriteriaCanBeAppliedAutomatically(to: group)
            let selected = selection.selectedMediaOption(in: group)
            func entry(_ title: String, _ choice: TrackChoice.Kind, isOn: Bool) -> NSMenuItem {
                let entry = NSMenuItem(title: title, action: #selector(choose(_:)), keyEquivalent: "")
                entry.target = self
                entry.representedObject = TrackChoice(item: item, group: group, kind: choice)
                entry.state = isOn ? .on : .off
                return entry
            }
            let automaticName = automatic ? selected.map { " — " + $0.displayName } ?? "" : ""
            var entries = [entry(L10n.text("Automatic") + automaticName, .automatic, isOn: automatic)]
            if group.allowsEmptySelection {
                entries.append(entry(L10n.text("Off"), .off, isOn: !automatic && selected == nil))
            }
            return entries + choices(in: group).map {
                entry($0.displayName, .option($0), isOn: !automatic && selected == $0)
            }
        }

        private final class TrackChoice {
            enum Kind { case automatic, off, option(AVMediaSelectionOption) }
            weak var item: AVPlayerItem?
            let group: AVMediaSelectionGroup
            let kind: Kind
            init(item: AVPlayerItem, group: AVMediaSelectionGroup, kind: Kind) {
                self.item = item
                self.group = group
                self.kind = kind
            }
        }

        /// A menu left open while the photo changed must not touch the next item.
        @objc private func choose(_ sender: NSMenuItem) {
            guard let choice = sender.representedObject as? TrackChoice, let item = choice.item,
                  item === source.player.currentItem else { return }
            switch choice.kind {
            case .automatic: item.selectMediaOptionAutomatically(in: choice.group)
            case .off: item.select(nil, in: choice.group)
            case .option(let option): item.select(option, in: choice.group)
            }
            refresh()
        }

        @objc private func tryAgain() { source.retry() }
    }
}

/// With Keyboard Navigation on, a click would take the review keys away from the
/// photo. Tab still reaches the button.
private final class ClickWithoutFocusPopUpButton: NSPopUpButton {
    override var acceptsFirstResponder: Bool {
        NSApp.currentEvent?.type != .leftMouseDown && super.acceptsFirstResponder
    }
}

@available(macOS 26.4, *)
extension MediaTracksPopUpButton.Coordinator: AVLegibleMediaOptionsMenuController.Delegate {
    nonisolated func legibleMenuController(_ menuController: AVLegibleMediaOptionsMenuController,
                                           didChange state: AVLegibleMediaOptionsMenuState) {
        Task { @MainActor [weak self] in self?.refreshFromSystem() }
    }

    private func refreshFromSystem() { update(to: source) }
}
