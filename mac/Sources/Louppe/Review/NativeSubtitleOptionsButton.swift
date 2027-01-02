import AVKit
import SwiftUI

/// AVKit owns current subtitle choices, including generated options, on current
/// macOS. A borderless pull-down, the control SwiftUI's `ValueMenu` uses, shows
/// the current value and opens the framework's accessible menu.
@available(macOS 26.4, *)
struct NativeSubtitleOptionsButton: NSViewRepresentable {
    let player: AVPlayer
    let expectedItem: AVPlayerItem
    let fallbackGroup: AVMediaSelectionGroup?
    var value: String = L10n.text("Automatic")

    func makeCoordinator() -> Coordinator {
        Coordinator(player: player, expectedItem: expectedItem, fallbackGroup: fallbackGroup)
    }

    func makeNSView(context: Context) -> NSPopUpButton {
        let button = context.coordinator.makeButton()
        context.coordinator.configure(player: player, item: expectedItem, group: fallbackGroup,
                                      enabled: context.environment.isEnabled, value: value)
        return button
    }

    func updateNSView(_ button: NSPopUpButton, context: Context) {
        context.coordinator.configure(player: player, item: expectedItem, group: fallbackGroup,
                                      enabled: context.environment.isEnabled, value: value)
    }

    /// Natural width when it fits, otherwise the offered width with the
    /// title cut at its tail.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView button: NSPopUpButton, context: Context) -> CGSize? {
        let natural = button.intrinsicContentSize
        guard let width = proposal.width, width.isFinite else { return natural }
        return CGSize(width: min(natural.width, max(0, width)), height: natural.height)
    }

    @MainActor
    final class Coordinator: NSObject, AVLegibleMediaOptionsMenuController.Delegate, NSMenuDelegate {
        let controller: AVLegibleMediaOptionsMenuController
        private weak var expectedItem: AVPlayerItem?
        private var fallbackGroup: AVMediaSelectionGroup?
        private weak var button: NSPopUpButton?
        private var environmentEnabled = true

        init(player: AVPlayer, expectedItem: AVPlayerItem, fallbackGroup: AVMediaSelectionGroup?) {
            controller = AVLegibleMediaOptionsMenuController(player: player)
            self.expectedItem = expectedItem
            self.fallbackGroup = fallbackGroup
            super.init()
            controller.delegate = self
        }

        func makeButton() -> NSPopUpButton {
            let button = NSPopUpButton(frame: .zero, pullsDown: true)
            button.isBordered = false
            (button.cell as? NSPopUpButtonCell)?.arrowPosition = .arrowAtCenter
            button.cell?.lineBreakMode = .byTruncatingTail
            // A pull-down shows its first item as the button title.
            button.addItem(withTitle: L10n.text("Automatic"))
            button.menu?.delegate = self
            button.setAccessibilityLabel(L10n.text("Subtitles"))
            self.button = button
            refreshEnabled()
            return button
        }

        func configure(player: AVPlayer, item: AVPlayerItem, group: AVMediaSelectionGroup?, enabled: Bool,
                       value: String = L10n.text("Automatic")) {
            if controller.player !== player { controller.player = player }
            expectedItem = item
            fallbackGroup = group
            environmentEnabled = enabled
            if let title = button?.item(at: 0), title.title != value {
                title.title = value
                button?.invalidateIntrinsicContentSize()
            }
            refreshEnabled()
        }

        /// Fills the pull-down from AVKit just before it opens, so its choices
        /// always describe the current item. Item 0 stays the title.
        func menuNeedsUpdate(_ menu: NSMenu) {
            while menu.numberOfItems > 1 { menu.removeItem(at: 1) }
            guard let options = menuForCurrentItem() else { return }
            menu.autoenablesItems = options.autoenablesItems
            let entries = options.items
            options.removeAllItems()
            entries.forEach(menu.addItem)
        }

        func menuForCurrentItem() -> NSMenu? {
            guard let expectedItem, expectedItem === controller.player.currentItem else { return nil }
            let native = controller.menu(contents: .legible)
            guard let group = fallbackGroup, !group.options.isEmpty else { return native }
            let options = group.options.filter { !$0.hasMediaCharacteristic(.containsOnlyForcedSubtitles) }
            let tracks = authoredTrackMenu(for: group, item: expectedItem)
            guard let native else { return tracks }
            let identifier = NSUserInterfaceItemIdentifier("louppe.subtitle-tracks")
            for entry in native.items where entry.identifier == identifier { native.removeItem(entry) }
            func titles(_ menu: NSMenu) -> [String] {
                menu.items.flatMap { [$0.title] + ($0.submenu.map(titles) ?? []) }
            }
            // AVKit can vend only On/Off/style controls for a local asset.
            // Keep every authored language reachable when that happens.
            func normalized(_ title: String) -> String {
                title.replacingOccurrences(of: "\u{FFFC}", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if !Set(titles(native).map(normalized)).isSuperset(of: options.map { normalized($0.displayName) }) {
                let entry = NSMenuItem(title: L10n.text("Subtitle tracks"), action: nil, keyEquivalent: "")
                entry.identifier = identifier
                entry.submenu = tracks
                native.addItem(entry)
            }
            return native
        }

        func authoredTrackMenu(for group: AVMediaSelectionGroup, item: AVPlayerItem) -> NSMenu {
            let tracks = NSMenu()
            let automatic = item.currentMediaSelection.mediaSelectionCriteriaCanBeAppliedAutomatically(to: group)
            let selected = item.currentMediaSelection.selectedMediaOption(in: group)
            func add(_ title: String, tag: Int, option: AVMediaSelectionOption? = nil, selected: Bool) {
                let entry = NSMenuItem(title: title, action: #selector(selectFallbackOption(_:)), keyEquivalent: "")
                entry.target = self
                entry.tag = tag
                entry.representedObject = TrackChoice(item: item, group: group, option: option)
                entry.state = selected ? .on : .off
                tracks.addItem(entry)
            }
            add(L10n.text("Automatic"), tag: 0, selected: automatic)
            if group.allowsEmptySelection {
                add(L10n.text("Off"), tag: 1, selected: !automatic && selected == nil)
            }
            for option in group.options where !option.hasMediaCharacteristic(.containsOnlyForcedSubtitles) {
                add(option.displayName, tag: 2, option: option, selected: !automatic && selected == option)
            }
            return tracks
        }

        private final class TrackChoice {
            weak var item: AVPlayerItem?
            let group: AVMediaSelectionGroup
            let option: AVMediaSelectionOption?
            init(item: AVPlayerItem, group: AVMediaSelectionGroup, option: AVMediaSelectionOption?) {
                self.item = item
                self.group = group
                self.option = option
            }
        }

        @objc private func selectFallbackOption(_ sender: NSMenuItem) {
            guard let expectedItem, expectedItem === controller.player.currentItem,
                  let choice = sender.representedObject as? TrackChoice,
                  choice.item === expectedItem else { return }
            let group = choice.group
            if sender.tag == 0 { expectedItem.selectMediaOptionAutomatically(in: group) }
            else if sender.tag == 1, group.allowsEmptySelection { expectedItem.select(nil, in: group) }
            else if let option = choice.option, group.options.contains(option) {
                expectedItem.select(option, in: group)
            }
        }

        private func refreshEnabled() {
            button?.isEnabled = environmentEnabled && expectedItem != nil && expectedItem === controller.player.currentItem
                && (controller.menuState.enabled.boolValue || fallbackGroup?.options.isEmpty == false)
        }

        nonisolated func legibleMenuController(_ menuController: AVLegibleMediaOptionsMenuController,
                                               didChange state: AVLegibleMediaOptionsMenuState) {
            Task { @MainActor [weak self] in self?.refreshEnabled() }
        }
    }
}
