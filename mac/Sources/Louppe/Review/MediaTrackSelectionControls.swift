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

struct MediaPlaybackSpeedControl: View {
    @ObservedObject var playback: VideoPlaybackController
    let isEnabled: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L10n.text("Playback speed"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
            Picker(
                L10n.text("Media playback speed"),
                selection: Binding(
                    get: { playback.playbackRate },
                    set: { playback.setPlaybackRate($0) }
                )
            ) {
                ForEach(VideoPlaybackController.availablePlaybackRates, id: \.self) {
                    rate in
                    Text(speedLabel(rate)).tag(rate)
                }
            }
            .pickerStyle(.segmented)
            .tint(Color.louppeFilledAccent)
            .labelsHidden()
            .disabled(!isEnabled)
            .accessibilityHint(L10n.text("Applies to video and audio playback."))
        }
    }

    private func speedLabel(_ rate: Double) -> String {
        rate.rounded() == rate ? "\(Int(rate))×" : "\(rate)×"
    }
}
