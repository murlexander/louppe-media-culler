import AVKit
import SwiftUI

enum MediaTrackOptionsResult {
    case loaded(subtitles: AVMediaSelectionGroup?, audio: AVMediaSelectionGroup?)
    case failed

    @MainActor
    static func load(
        from asset: AVAsset,
        loader: @MainActor (AVAsset, AVMediaCharacteristic) async throws -> AVMediaSelectionGroup? = {
            try await $0.loadMediaSelectionGroup(for: $1)
        }
    ) async throws -> Self {
        do {
            try Task.checkCancellation()
            let subtitles = try await loader(asset, .legible)
            try Task.checkCancellation()
            let audio = try await loader(asset, .audible)
            try Task.checkCancellation()
            return .loaded(subtitles: subtitles, audio: audio)
        } catch {
            if error is CancellationError || Task.isCancelled { throw CancellationError() }
            return .failed
        }
    }
}

/// The current AVPlayerItem owns both automatic criteria and manual choices.
/// Info loads only that item's optional groups; Gallery and Grid share it.
struct MediaTrackSelectionControls: View {
    let item: PhotoItem
    @ObservedObject var playback: VideoPlaybackController
    var loadOptions: @MainActor (AVAsset) async throws -> MediaTrackOptionsResult = {
        try await MediaTrackOptionsResult.load(from: $0)
    }

#if LOUPPE_TEST_SEAMS
    var onOptionsLoadFinishedForTesting: ((AVPlayerItem) -> Void)?
#endif

    private enum Choice: Hashable {
        case automatic, off
        case option(AVMediaSelectionOption)
    }

    private struct LoadRequest: Equatable {
        let item: ObjectIdentifier?
        let retry: UInt64
    }

    @State private var retryGeneration: UInt64 = 0
    @State private var loadingFailed = false
    @State private var loadedItem: AVPlayerItem?
    @State private var subtitles: AVMediaSelectionGroup?
    @State private var audio: AVMediaSelectionGroup?
    @State private var subtitleChoice = Choice.automatic
    @State private var audioChoice = Choice.automatic
    @State private var automaticSubtitleName: String?
    @State private var automaticAudioName: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if loadingFailed, loadedItem === playback.player.currentItem, playback.represents(item) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.text("Couldn't load audio and subtitle options."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button(L10n.text("Try Again")) { retryGeneration &+= 1 }
                        .buttonStyle(.borderless)
                        .tint(Color.primary)
                        .accessibilityLabel(L10n.text("Try Again"))
                }
            } else {
                if playback.represents(item), let current = playback.player.currentItem {
                    if #available(macOS 26.4, *) {
                        InfoValueRow(title: L10n.text("Subtitles")) {
                            NativeSubtitleOptionsButton(player: playback.player, expectedItem: current,
                                                        fallbackGroup: loadedItem === current ? subtitles : nil,
                                                        value: nativeSubtitleValue(for: current))
                        }
                    }
                }
                if loadedItem === playback.player.currentItem, playback.represents(item) {
                    if #unavailable(macOS 26.4) {
                        if let subtitles, !subtitles.options.isEmpty {
                            trackPicker(L10n.text("Subtitles"), group: subtitles, choice: $subtitleChoice)
                        }
                    }
                    if let audio, audio.options.count > 1 {
                        trackPicker(L10n.text("Audio track"), group: audio, choice: $audioChoice)
                    }
                } else if playback.represents(item), playback.player.currentItem != nil {
                    ProgressView().controlSize(.small)
                        .accessibilityLabel(L10n.text("Loading media options"))
                }
            }
        }
        .task(id: LoadRequest(item: playback.player.currentItem.map(ObjectIdentifier.init), retry: retryGeneration)) {
            loadedItem = nil
            loadingFailed = false
            subtitles = nil
            audio = nil
            guard playback.represents(item), let current = playback.player.currentItem else { return }
#if LOUPPE_TEST_SEAMS
            defer { onOptionsLoadFinishedForTesting?(current) }
#endif
            do {
                let result = try await loadOptions(current.asset)
                guard !Task.isCancelled, current === playback.player.currentItem,
                      playback.represents(item) else { return }
                loadedItem = current
                switch result {
                case .loaded(let subtitleGroup, let audioGroup):
                    subtitles = subtitleGroup
                    audio = audioGroup
                    refreshChoices()
                case .failed:
                    loadingFailed = true
                }
            } catch {
                return
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVPlayerItem.mediaSelectionDidChangeNotification)) { notification in
            guard let changed = notification.object as? AVPlayerItem,
                  changed === loadedItem, changed === playback.player.currentItem else { return }
            refreshChoices()
        }
    }

    /// Before the item's groups load, AVPlayer applies automatic criteria.
    private func nativeSubtitleValue(for current: AVPlayerItem) -> String {
        guard loadedItem === current else { return L10n.text("Automatic") }
        guard let subtitles, !subtitles.options.isEmpty else { return L10n.text("Off") }
        return choiceTitle(subtitleChoice, in: subtitles)
    }

    private func trackPicker(_ title: String, group: AVMediaSelectionGroup, choice: Binding<Choice>) -> some View {
        InfoValueRow(title: title) {
            ValueMenu(title, value: choiceTitle(choice.wrappedValue, in: group), selection: Binding(
                get: { choice.wrappedValue },
                set: { select($0, in: group) }
            )) {
                Text(verbatim: automaticTitle(in: group)).tag(Choice.automatic)
                if group.allowsEmptySelection {
                    Text(L10n.text("Off")).tag(Choice.off)
                }
                ForEach(group.options, id: \.self) { option in
                    Text(verbatim: option.displayName).tag(Choice.option(option))
                }
            }
        }
    }

    private func automaticTitle(in group: AVMediaSelectionGroup) -> String {
        L10n.text("Automatic") + ((group === audio ? automaticAudioName : automaticSubtitleName)
            .map { " — " + $0 } ?? "")
    }

    private func choiceTitle(_ choice: Choice, in group: AVMediaSelectionGroup) -> String {
        switch choice {
        case .automatic: return automaticTitle(in: group)
        case .off: return L10n.text("Off")
        case .option(let option): return option.displayName
        }
    }

    private func select(_ choice: Choice, in group: AVMediaSelectionGroup) {
        guard let loadedItem, loadedItem === playback.player.currentItem,
              playback.represents(item) else { return }
        switch choice {
        case .automatic:
            loadedItem.selectMediaOptionAutomatically(in: group)
        case .off:
            guard group.allowsEmptySelection else { return }
            loadedItem.select(nil, in: group)
        case .option(let option):
            guard group.options.contains(option) else { return }
            loadedItem.select(option, in: group)
        }
        refreshChoices()
    }

    private func refreshChoices() {
        guard let loadedItem, loadedItem === playback.player.currentItem else { return }
        func choice(in group: AVMediaSelectionGroup?) -> Choice {
            guard let group else { return .automatic }
            let selection = loadedItem.currentMediaSelection
            if selection.mediaSelectionCriteriaCanBeAppliedAutomatically(to: group) { return .automatic }
            return selection.selectedMediaOption(in: group).map(Choice.option) ?? .off
        }
        subtitleChoice = choice(in: subtitles)
        audioChoice = choice(in: audio)
        func automaticName(in group: AVMediaSelectionGroup?) -> String? {
            guard let group, loadedItem.currentMediaSelection.mediaSelectionCriteriaCanBeAppliedAutomatically(to: group) else { return nil }
            return loadedItem.currentMediaSelection.selectedMediaOption(in: group)?.displayName
        }
        automaticSubtitleName = automaticName(in: subtitles)
        automaticAudioName = automaticName(in: audio)
    }
}

/// Info's value row, as Color label: caption on the leading side, the current
/// value and its menu indicator on the trailing side. A long value is cut at
/// its tail to fit the pane; menus and VoiceOver keep the full name.
struct InfoValueRow<Control: View>: View {
    let title: String
    @ViewBuilder var control: () -> Control

    var body: some View {
        HStack(spacing: 8) {
            Text(verbatim: title)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize()
            Spacer(minLength: 0)
            control()
        }
    }
}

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
