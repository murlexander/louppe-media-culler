import Combine
import Foundation
import os

/// Welcome's recent folders. A folder is listed once its bookmark resolved.
@MainActor
final class RecentFolders {
    /// Both announce through the store, because Welcome follows the store.
    var folders: [URL] = [] { willSet { storeWillChange?.send() } }
    /// Stored folders that haven't resolved yet. Welcome keeps their place.
    private(set) var pendingCount = 0 { willSet { storeWillChange?.send() } }

    private let defaults: UserDefaults
    private let operations: SecurityScopedFolderBookmarks.Operations
    private var recents: SecurityScopedFolderBookmarks.Recents
    private var beingResolved: [SecurityScopedFolderBookmarks.Entry] = []
    /// Those a drive came or went during.
    private var toResolveAgain: [SecurityScopedFolderBookmarks.Entry] = []
    private var volumeObserver: AnyCancellable?
    private var storeWillChange: ObservableObjectPublisher?

    init(defaults: UserDefaults, operations: SecurityScopedFolderBookmarks.Operations) {
        self.defaults = defaults
        self.operations = operations
        recents = SecurityScopedFolderBookmarks.Recents(from: defaults)
    }

    /// Normally ready before the first window. A sleeping drive or a silent server
    /// adds its folders later instead of holding launch.
    func load(following volumeEvents: PassthroughSubject<PinnedFolderVolumeEvent, Never>,
              announcingTo storeWillChange: ObservableObjectPublisher) {
        self.storeWillChange = storeWillChange
        resolve(recents.unlisted, holdingLaunch: true)
        // A folder on a drive that wasn't connected comes back with the drive.
        volumeObserver = volumeEvents.sink { [weak self] event in
            MainActor.assumeIsolated {
                guard let self else { return }
                // One being looked for now may have missed the change.
                self.toResolveAgain = self.beingResolved
                if case .unmounted(let volumeURL) = event {
                    if let volumeURL { self.recents.hide(onVolumeAt: volumeURL) }
                    self.folders = self.recents.folders
                    return
                }
                self.resolve(self.recents.unlisted.filter { !self.beingResolved.contains($0) })
            }
        }
    }

    private func resolve(_ entries: [SecurityScopedFolderBookmarks.Entry], holdingLaunch: Bool = false) {
        guard !entries.isEmpty else { return }
        beingResolved += entries
        let operations = operations
        // Nil once launch stopped waiting: later results arrive one by one.
        let early = OSAllocatedUnfairLock<[SecurityScopedFolderBookmarks.ResolvedRecent]?>(
            initialState: holdingLaunch ? [] : nil)
        let group = DispatchGroup()
        for entry in entries {
            DispatchQueue.global(qos: .userInitiated).async(group: group) { [weak self] in
                let resolved = SecurityScopedFolderBookmarks.resolve(entry, operations: operations)
                let isLate = early.withLock { results in
                    results?.append(resolved)
                    return results == nil
                }
                if isLate { Task { @MainActor [weak self] in self?.finishResolving([resolved]) } }
            }
        }
        guard holdingLaunch else { return }
        _ = group.wait(timeout: .now() + .milliseconds(100))
        finishResolving(early.withLock { results in
            defer { results = nil }
            return results ?? []
        })
        pendingCount = beingResolved.count
    }

    /// Gives up on a folder that doesn't answer.
    func waitUntilResolved(upTo limit: Duration = .seconds(5)) async {
        let deadline = ContinuousClock.now + limit
        while !beingResolved.isEmpty, !Task.isCancelled, .now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    private func finishResolving(_ results: [SecurityScopedFolderBookmarks.ResolvedRecent]) {
        var again: [SecurityScopedFolderBookmarks.Entry] = []
        for resolved in results {
            recents.apply(resolved)
            if let index = beingResolved.firstIndex(of: resolved.stored) { beingResolved.remove(at: index) }
            if let index = toResolveAgain.firstIndex(of: resolved.stored) {
                toResolveAgain.remove(at: index)
                again.append(resolved.refreshed)
            }
        }
        recents.store(to: defaults)
        resolve(again)
        let pending = min(pendingCount, beingResolved.count)
        if pendingCount != pending { pendingCount = pending }
        if folders != recents.folders { folders = recents.folders }
    }

    func add(_ url: URL) {
        guard !LouppeLaunchEnvironment.isBackgroundLaunch() else { return }
        recents.open(url, operations: operations)
        recents.store(to: defaults)
        folders = recents.folders
    }
}
