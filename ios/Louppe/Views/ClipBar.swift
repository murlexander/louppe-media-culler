import AVFoundation
import Photos
import SwiftUI
import Synchronization

/// The video in view: opened, played, and moved about by the bar. The viewer keeps it, so
/// that a turned iPhone goes on with it.
@MainActor @Observable final class Clip {
    private(set) var id: String?
    @ObservationIgnored private var edits = 0
    /// Goes up with every opening and every end, so that one that was given up changes nothing any more.
    @ObservationIgnored private var turn = 0
    /// Only for the video it was opened for, so that a photo that comes next never shows the one before.
    private var opened: VideoClip.Opened?
    /// The player has read enough of it to move about.
    private(set) var isReady = false
    private(set) var isPlaying = false
    /// In seconds.
    private(set) var time = 0.0
    private(set) var length = 0.0
    /// How much of it has come from the camera or from iCloud.
    private(set) var part: Double?
    var problem: String?
    /// For the next videos too, until he turns the sound on or the app starts anew: he goes through many in a row.
    private(set) var isMuted = Clip.wasMuted { didSet { Self.wasMuted = isMuted } }
    private static var wasMuted = false
    /// Known once the player has read enough of it.
    private(set) var isSoundless = false
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var clock: Any?
    @ObservationIgnored private var endings: [any NSObjectProtocol] = []
    @ObservationIgnored private var state: NSKeyValueObservation?
    /// The place the finger wants next, while the player still goes to the last one.
    @ObservationIgnored private var wanted: Double?
    @ObservationIgnored private var isSeeking = false
    @ObservationIgnored private var isHeld = false
    /// Off until Play.
    @ObservationIgnored private var sound = Sound.off
    /// How many changes of the sound are on the way. The player may stand still for them, and that is not a pause.
    @ObservationIgnored private var changes = 0

    func player(of id: String) -> AVPlayer? { self.id == id ? opened?.player : nil }

    /// Another photo is in view, or this one was edited or came back with its card.
    func show(_ photo: Photo, edits: Int) {
        guard photo.id != id || edits != self.edits else { return }
        end()
        guard photo.isVideo else { return }
        (id, self.edits, length) = (photo.id, edits, photo.duration ?? 0)
    }

    func end() {
        guard id != nil else { return }
        stopOpening()
        close()
        (id, problem) = (nil, nil)
    }

    private func close() {
        if let player = opened?.player {
            player.pause()
            if let clock { player.removeTimeObserver(clock) }
        }
        endings.forEach(NotificationCenter.default.removeObserver)
        state?.invalidate()
        opened?.done()
        if sound != .off { Self.sounds.async { [sound] in Self.change(from: sound, to: .off) } }
        if isSoundless { isSoundless = false }
        (opened, clock, endings, state, wanted) = (nil, nil, [], nil, nil)
        (sound, isReady, isPlaying, isSeeking, isHeld, time) = (.off, false, false, false, false, 0)
    }

    /// Ready before he taps, where that costs nothing. What fails is said only after a tap on Play.
    func prepare() async {
        guard let id, opened == nil, work == nil, !CardPhoto.isOnCard(id) else { return }
        turn += 1
        await open(id, turn, isAsked: false)
    }

    func toggle() {
        problem = nil
        if isPlaying { return pause() }
        if opened != nil { return play() }
        guard let id, work == nil else { return }
        turn += 1
        work = Task { [turn] in
            await open(id, turn, isAsked: true)
            guard self.turn == turn else { return }
            (work, part) = (nil, nil)
            if opened != nil { play() }
        }
    }

    func stopOpening() {
        turn += 1
        work?.cancel()
        (work, part) = (nil, nil)
    }

    private func open(_ id: String, _ turn: Int, isAsked: Bool) async {
        do {
            let new = try await VideoClip.open(id, isAsked: isAsked) { if self.turn == turn, self.work != nil { self.part = $0 } }
            guard self.turn == turn else { return new.done() }
            take(new)
        } catch is CancellationError {} catch { if isAsked, self.turn == turn { problem = error.localizedDescription } }
    }

    private func take(_ new: VideoClip.Opened) {
        opened = new
        let player = new.player, item = player.currentItem
        player.actionAtItemEnd = .pause
        player.isMuted = isMuted
        clock = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] now in
            MainActor.assumeIsolated {
                guard let self, !self.isHeld, !self.isSeeking, self.changes == 0 else { return }
                self.time = now.seconds
                if let real = player.currentItem?.duration.seconds, real.isFinite, real != self.length { self.length = real }
                // Something else stopped it, such as a call or headphones that were pulled out.
                let isPlaying = player.timeControlStatus != .paused
                if self.isPlaying != isPlaying { self.isPlaying = isPlaying }
            }
        }
        state = item?.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            let status = item.status, why = item.error?.localizedDescription
            Task { @MainActor in
                guard let self, self.opened?.player === player else { return }
                if status == .failed { return self.fail(why) }
                self.isReady = status == .readyToPlay
                let kinds = player.currentItem?.tracks.compactMap { $0.assetTrack?.mediaType } ?? []
                if self.isReady, !kinds.isEmpty, !kinds.contains(.audio) { self.isSoundless = true }
            }
        }
        endings = [
            NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.isPlaying = false }
            },
            NotificationCenter.default.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: item, queue: .main) { [weak self] note in
                let why = (note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? any Error)?.localizedDescription
                MainActor.assumeIsolated { self?.fail(why) }
            },
        ]
    }

    /// The card was pulled out, or iOS can't play this kind. Play opens it anew.
    private func fail(_ why: String?) {
        let isAsked = sound != .off
        close()
        if isAsked { problem = why ?? "This video can’t be played." }
    }

    private func play() {
        guard let player = opened?.player else { return }
        if length > 0, time >= length - 0.05 { go(to: 0) }
        let new: Sound = isMuted || isSoundless ? .muted : .on
        if sound != new {
            Self.sounds.sync { [sound] in Self.change(from: sound, to: new) }
            sound = new
        }
        player.play()
        isPlaying = true
    }

    func pause() {
        opened?.player.pause()
        isPlaying = false
    }

    func toggleSound() {
        isMuted.toggle()
        guard let player = opened?.player else { return }
        player.isMuted = isMuted
        let old = sound, new: Sound = isMuted ? .muted : .on
        // A video that stands still stops no music. Play does that.
        guard old != .off, old != new, isMuted || isPlaying else { return }
        sound = new
        changes += 1
        // The other app goes on only once this one is still, so the picture waits for a moment.
        if isMuted, Self.hasStopped.withLock({ $0 }) { player.pause() }
        Self.sounds.async { [weak self] in
            Self.change(from: old, to: new)
            Task { @MainActor in
                guard let self else { return }
                self.changes -= 1
                if self.opened?.player === player, self.isPlaying, !self.isHeld { player.play() }
            }
        }
    }

    private enum Sound { case off, on, muted }
    /// One change after the other, so that the end of one video never silences the next.
    private nonisolated static let sounds = DispatchQueue(label: "video sound", qos: .userInitiated)
    /// A video of this app has stopped the music of another. It stays so, because the music may take a while to go on.
    private nonisolated static let hasStopped = Mutex(false)

    /// He asked for this video, so it is heard in silent mode too. Music that it stopped goes on once the video is
    /// muted or left, and a muted one never stops any.
    private nonisolated static func change(from old: Sound, to new: Sound) {
        let session = AVAudioSession.sharedInstance()
        switch new {
        case .on:
            if session.isOtherAudioPlaying { hasStopped.withLock { $0 = true } }
            try? session.setCategory(.playback, mode: .moviePlayback)
            // The player has the session already and would not ask for it again.
            if old == .muted { try? session.setActive(true) }
        case .muted:
            if old == .on, hasStopped.withLock({ $0 }) { try? session.setActive(false, options: .notifyOthersOnDeactivation) }
            // Only the default mode mixes with others.
            try? session.setCategory(.playback, mode: .default, options: .mixWithOthers)
        case .off:
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    // MARK: The bar

    /// The picture holds still under the finger, and runs on after it if it ran before.
    func hold(_ isHeld: Bool) {
        self.isHeld = isHeld
        // Near enough while the finger moves, and exact where it lifts.
        if !isHeld { go(to: time) }
        guard isPlaying, let player = opened?.player else { return }
        if isHeld { player.pause() } else { player.play() }
    }

    /// One place after the other: a new one waits until the picture of the last is there, or none would show.
    func go(to seconds: Double) {
        time = seconds
        wanted = seconds
        guard !isSeeking else { return }
        seek()
    }

    private func seek() {
        guard let wanted, isReady, let player = opened?.player else { (self.wanted, isSeeking) = (nil, false); return }
        self.wanted = nil
        isSeeking = true
        let slack = isHeld ? CMTime(value: 1, timescale: 10) : .zero
        player.seek(to: CMTime(seconds: wanted, preferredTimescale: 600), toleranceBefore: slack, toleranceAfter: slack) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.opened?.player === player else { return }
                if self.wanted == nil { self.isSeeking = false } else { self.seek() }
            }
        }
    }
}

/// Play, a line to move along and the sound, over the lower edge of a video as in Photos.
struct ClipBar: View {
    let photo: Photo
    let clip: Clip
    static let height: CGFloat = 48

    var body: some View {
        HStack(spacing: 4) {
            if clip.part != nil {
                Button("Stop", systemImage: "stop.fill") { clip.stopOpening() }.modifier(Look())
            } else {
                Button(clip.isPlaying ? "Pause" : "Play", systemImage: clip.isPlaying ? "pause.fill" : "play.fill") { clip.toggle() }
                    .modifier(Look()).contentTransition(.symbolEffect(.replace)).moves(with: clip.isPlaying)
            }
            Group {
                if let part = clip.part { ProgressView(value: part).accessibilityLabel("Loading the video") } else { line }
            }
            Button(clip.isMuted ? "Unmute" : "Mute", systemImage: clip.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill") { clip.toggleSound() }
                .modifier(Look()).contentTransition(.symbolEffect(.replace)).moves(with: clip.isMuted)
                .disabled(clip.isSoundless)
        }
        .frame(height: Self.height)
        .contentShape(.capsule)
        // What falls beside the buttons and the line is not meant for the photo under them.
        .onTapGesture {}
        .glassEffect(.regular.interactive(), in: .capsule)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("clip bar")
        .tint(.white).foregroundStyle(.white)
        .frame(maxWidth: 560)
        .padding(.horizontal, 16).padding(.bottom, 10)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }

    private var line: some View {
        ClipLine(time: clip.time, length: clip.length, isReady: clip.isReady, hold: { clip.hold($0) }, move: { clip.go(to: $0) })
    }

    private struct Look: ViewModifier {
        func body(content: Content) -> some View {
            content.labelStyle(.iconOnly).buttonStyle(.plain).font(.title3)
                .frame(width: 52, height: ClipBar.height).contentShape(.rect).pointed(.circle)
        }
    }
}

/// The system's line for media, without a thumb.
private struct ClipLine: UIViewRepresentable {
    let time: Double
    let length: Double
    let isReady: Bool
    let hold: (Bool) -> Void
    let move: (Double) -> Void

    final class Line: UISlider {
        var hold: (Bool) -> Void = { _ in }
        var move: (Double) -> Void = { _ in }

        override func accessibilityIncrement() { step(1) }
        override func accessibilityDecrement() { step(-1) }

        private func step(_ by: Float) {
            value += by * max(1, maximumValue / 10)
            move(Double(value))
        }
    }

    func makeUIView(context: Context) -> Line {
        let line = Line()
        line.sliderStyle = .thumbless
        line.minimumTrackTintColor = .white
        line.accessibilityLabel = "Place in the Video"
        line.addAction(UIAction { [unowned line] _ in line.hold(true) }, for: .touchDown)
        line.addAction(UIAction { [unowned line] _ in line.move(Double(line.value)) }, for: .valueChanged)
        line.addAction(UIAction { [unowned line] _ in line.hold(false) }, for: [.touchUpInside, .touchUpOutside, .touchCancel])
        line.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return line
    }

    func updateUIView(_ line: Line, context: Context) {
        (line.hold, line.move) = (hold, move)
        line.isEnabled = isReady
        line.maximumValue = Float(max(length, 0.1))
        if !line.isTracking { line.value = Float(time) }
        line.accessibilityValue = "\(CardWords.length(time)) of \(CardWords.length(length))"
    }
}

/// A pane that plays the video in it, in its place and at its zoom.
struct ClipPane<Pane: View>: View {
    let photo: Photo
    let edits: Int
    let clip: Clip
    let say: (String) -> Void
    @ViewBuilder let pane: (AVPlayer?) -> Pane

    var body: some View {
        pane(clip.player(of: photo.id))
            .overlay(alignment: .bottom) {
                ZStack { if photo.isVideo { ClipBar(photo: photo, clip: clip) } }.animation(.easeOut(duration: 0.15), value: photo.isVideo)
            }
            .onChange(of: "\(photo.id) \(edits)", initial: true) { clip.show(photo, edits: edits) }
            .onChange(of: clip.problem) { if let problem = clip.problem { say(problem); clip.problem = nil } }
            .task(id: "\(photo.id) \(edits)") {
                guard photo.isVideo else { return }
                // Not for one that is only flicked past.
                try? await Task.sleep(for: .milliseconds(200))
                if !Task.isCancelled { await clip.prepare() }
            }
    }
}

@MainActor enum VideoClip {
    /// `done` gives back what the player needed, such as a copy.
    struct Opened { let player: AVPlayer; let done: () -> Void }

    enum Failure: LocalizedError {
        case inCloud, unreadable

        var errorDescription: String? {
            switch self {
            case .inCloud: "The download from iCloud failed."
            case .unreadable: "Photos could not open this video."
            }
        }
    }

    /// The original of a video that is only in iCloud may be downloaded, by a tap on Play and for that one alone.
    static let mayDownload = true

    private struct Found: @unchecked Sendable { let item: AVPlayerItem?; let failure: (any Error)? }

    /// The answer of Photos, or the end of the wait for it, whichever comes first.
    private final class Answer: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Found, Never>?
        private var found: Found?
        private var request: PHImageRequestID?

        func wait(_ continuation: CheckedContinuation<Found, Never>) {
            let known = lock.withLock { () -> Found? in
                if found == nil { self.continuation = continuation }
                return found
            }
            if let known { continuation.resume(returning: known) }
        }

        func started(_ request: PHImageRequestID) {
            if lock.withLock({ self.request = request; return found?.failure is CancellationError }) { PHImageManager.default().cancelImageRequest(request) }
        }

        func give(_ new: Found) {
            lock.withLock { () -> CheckedContinuation<Found, Never>? in
                guard found == nil else { return nil }
                found = new
                defer { continuation = nil }
                return continuation
            }?.resume(returning: new)
        }

        func cancel() {
            give(Found(item: nil, failure: CancellationError()))
            if let request = lock.withLock({ request }) { PHImageManager.default().cancelImageRequest(request) }
        }
    }

    private static func item(of asset: PHAsset, isDownload: Bool, progress: @escaping @MainActor (Double) -> Void) async throws -> AVPlayerItem {
        let options = PHVideoRequestOptions()
        options.isNetworkAccessAllowed = false
        if isDownload {
            options.isNetworkAccessAllowed = VideoClip.mayDownload
        }
        options.progressHandler = { @Sendable part, _, _, _ in Task { @MainActor in progress(part) } }
        let answer = Answer()
        let found = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                answer.wait(continuation)
                answer.started(PHImageManager.default().requestPlayerItem(forVideo: asset, options: options) { @Sendable item, info in
                    let isInCloud = info?[PHImageResultIsInCloudKey] as? Bool == true || (info?[PHImageErrorKey] as? any Error).map(ShareMaker.isInCloud) == true
                    answer.give(Found(item: item, failure: item != nil ? nil : isInCloud ? Failure.inCloud : Failure.unreadable))
                })
            }
        } onCancel: { answer.cancel() }
        guard let item = found.item else { throw found.failure ?? Failure.unreadable }
        return item
    }

    static func open(_ id: String, isAsked: Bool, progress: @escaping @MainActor (Double) -> Void) async throws -> VideoClip.Opened {
        if !CardPhoto.isOnCard(id) {
            guard let asset = ImageLoader.shared.asset(id) else { throw Failure.unreadable }
            do { return try await Opened(player: AVPlayer(playerItem: item(of: asset, isDownload: false, progress: progress))) {} } catch let first as Failure where isAsked {
                // Photos does not always say that the original is only in iCloud.
                progress(0)
                do { return try await Opened(player: AVPlayer(playerItem: item(of: asset, isDownload: true, progress: progress))) {} } catch is Failure { throw first }
            }
        }
        guard let origin = CardPictures.shared.origin(id), let file = origin.shot.video else { throw CardError.disconnected }
        if let address = try await origin.card.address(of: file) {
            let isScoped = address.startAccessingSecurityScopedResource()
            return VideoClip.Opened(player: AVPlayer(url: address)) { if isScoped { address.stopAccessingSecurityScopedResource() } }
        }
        guard Importer.freeSpace > file.size + Importer.reserve else { throw CocoaError(.fileWriteOutOfSpace) }
        let place = URL.temporaryDirectory.appending(path: "video-\(UUID().uuidString).\(file.type)")
        progress(0)
        do {
            try await origin.queue.run("video " + id, .inView) {
                try await origin.card.copy(file, to: place) { done in Task { @MainActor in progress(Double(done) / Double(file.size)) } }
            }
        } catch {
            try? FileManager.default.removeItem(at: place)
            throw error
        }
        return VideoClip.Opened(player: AVPlayer(url: place)) { try? FileManager.default.removeItem(at: place) }
    }
}
