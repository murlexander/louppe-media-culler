import Observation
import Photos

/// Which photos have only a small copy here, the original being in iCloud. It asks for the first
/// bytes of the file and never for a download.
@MainActor @Observable final class CloudState {
    static let shared = CloudState()
    private(set) var away: Set<String> = []
    @ObservationIgnored private var known: Set<String> = []
    @ObservationIgnored private var waiting: [String: [(Bool) -> Void]] = [:]
    @ObservationIgnored private var line: [String] = []
    @ObservationIgnored private var running = 0

    /// The most that wait for an answer: more than any screen shows. After a long scroll the tiles that are
    /// long out of sight would otherwise be looked at for minutes, and hold up the pictures of those in view.
    static let longestLine = 400

    /// Answers at once when it knows.
    func check(_ id: String, then answer: @escaping (Bool) -> Void = { _ in }) {
        if known.contains(id) { return answer(away.contains(id)) }
        waiting[id, default: []].append(answer)
        guard waiting[id]!.count == 1 else { return }
        line.append(id)
        if line.count > Self.longestLine { waiting[line.removeFirst()] = nil }
        next()
    }

    /// The tile that asked shows another photo now. Each answer reads from a file, and nobody waits for this one.
    func leave(_ id: String) {
        guard waiting[id]?.count == 1, let place = line.lastIndex(of: id) else { return }
        line.remove(at: place)
        waiting[id] = nil
    }

    /// Photos may have been downloaded or sent off since.
    func forget() { known = [] }

    private func next() {
        // The tile asked for last is the one in view.
        // Few at a time: each holds up everyone else who asks Photos something.
        while running < 2, !line.isEmpty {
            running += 1
            Task {
                await Foreground.shared.waitForUseAtRest()
                guard let id = line.popLast() else { running -= 1; return }
                let isAway = await Self.isAway(ImageLoader.shared.asset(id))
                running -= 1
                known.insert(id)
                if isAway != away.contains(id) { if isAway { away.insert(id) } else { away.remove(id) } }
                for answer in waiting.removeValue(forKey: id) ?? [] { answer(isAway) }
                next()
            }
        }
    }

    private nonisolated static func isAway(_ asset: PHAsset?) async -> Bool {
        guard let asset else { return false }
        let resources = PHAssetResource.assetResources(for: asset)
        guard let shown = [.fullSizePhoto, .photo, .fullSizeVideo, .video].lazy.compactMap({ type in resources.first { $0.type == type } }).first else { return false }
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = false
        let once = Once()
        return await withCheckedContinuation { continuation in
            once.continuation = continuation
            let request = PHAssetResourceManager.default().requestData(for: shown, options: options) { _ in
                once.answer(false)
            } completionHandler: { error in
                once.answer(error != nil)
            }
            once.stop { PHAssetResourceManager.default().cancelDataRequest(request) }
        }
    }

    /// The lock is let go before anything of Photos is called, which may answer on the same thread.
    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var isDone = false
        private var cancel: (() -> Void)?
        var continuation: CheckedContinuation<Bool, Never>?

        func answer(_ value: Bool) {
            lock.lock()
            let isFirst = !isDone, cancel = cancel
            isDone = true
            lock.unlock()
            guard isFirst else { return }
            continuation?.resume(returning: value)
            cancel?()
        }

        func stop(_ cancel: @escaping () -> Void) {
            lock.lock()
            let isLate = isDone
            if !isLate { self.cancel = cancel }
            lock.unlock()
            if isLate { cancel() }
        }
    }
}
