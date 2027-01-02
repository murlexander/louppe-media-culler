import Foundation

/// Saves where the photographer is in a pinned folder: soon after they stop
/// moving, and before Close or Quit returns.
@MainActor
final class PinnedPositionSaver {
    private struct Pending {
        let identity: PinnedFolderIdentity
        let position: PinnedFolderPosition
        let sequence: UInt64
    }

    private let pinnedFolders: PinnedFoldersStore
    private var pending: [Pending] = []
    private var sequence: UInt64 = 0
    private var timer: Task<Void, Never>?
    private var writeTask: Task<Void, Never>?

    init(pinnedFolders: PinnedFoldersStore) { self.pinnedFolders = pinnedFolders }

    func record(_ position: PinnedFolderPosition, for identity: PinnedFolderIdentity) {
        sequence &+= 1
        let latest = Pending(identity: identity, position: position, sequence: sequence)
        if let index = pending.firstIndex(where: { $0.identity == identity }) {
            pending[index] = latest
        } else if pending.count < PinnedFoldersPersistence.maximumRecords {
            pending.append(latest)
        } else {
            pinnedFolders.reportPositionFailure()
        }
    }

    func schedule() {
        guard !pending.isEmpty, timer == nil else { return }
        // One fixed deadline; continuous scrolling can't postpone it.
        timer = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            await self?.flush()
        }
    }

    func flush() async {
        timer?.cancel()
        timer = nil
        // Joining an older batch must still attempt this position before Close or
        // Quit returns.
        let target = sequence
        var attempted: Set<UInt64> = []
        while true {
            if let writeTask {
                await finish(writeTask)
                continue
            }
            let snapshots = pending.filter { $0.sequence <= target && !attempted.contains($0.sequence) }
            guard !snapshots.isEmpty else { break }
            attempted.formUnion(snapshots.map(\.sequence))
            let task = Task { [weak self] in
                guard let self else { return }
                for snapshot in snapshots {
                    guard await self.pinnedFolders.savePosition(snapshot.position, for: snapshot.identity) else { continue }
                    self.pending.removeAll { $0.sequence == snapshot.sequence }
                }
            }
            writeTask = task
            await finish(task)
        }
        // A failure is tried once per checkpoint; later captures keep their timer.
        if pending.contains(where: { $0.sequence > target }) { schedule() }
    }

    private func finish(_ task: Task<Void, Never>) async {
        await task.value
        if writeTask == task { writeTask = nil }
    }
}
