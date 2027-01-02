import Foundation

/// Where a cleaned-up photo was in `items` and where its files are now.
struct RemovedPhoto: Sendable {
    let index: Int
    let item: PhotoItem
    let trashedFiles: [TrashedFile]
}

enum UndoStep {
    /// Full before-images, one per file; the dimension says what undo restores.
    /// A whole batch is one step.
    case metadata(MetadataDimension, [PhotoFileMetadataSnapshot], previousFileID: String?)
    case cleanUp([RemovedPhoto], previousItemID: String?, previousIndex: Int, pairComponents: Bool)
    case organization(SourceOrganizationUndoRecord)

    /// Bytes charged against the budget: reserved capacity, not element count.
    var retainedBytes: Int {
        guard case .metadata(_, let previous, _) = self else { return 0 }
        return previous.capacity * MemoryLayout<PhotoFileMetadataSnapshot>.stride
    }
}

struct UndoHistory {
    static let stepLimit = 500
    /// Before-images take 72 bytes per file: 500 whole-folder batches of 100k
    /// RAW+JPEG pairs would retain 6.7 GiB. So history also has a byte budget:
    /// 256 MiB up to 16 GB of memory, then about 2% of it, at most 2 GiB.
    static let defaultByteBudget: Int = {
        let memory = ProcessInfo.processInfo.physicalMemory
        return memory > 16 << 30 ? Int(min(2 << 30, max(256 << 20, memory / 50))) : 256 << 20
    }()

    private(set) var steps: [UndoStep] = []
    var byteBudget = defaultByteBudget

    var retainedBytes: Int { steps.reduce(0) { $0 + $1.retainedBytes } }

    /// The oldest metadata steps go first. The newest always survives, and file
    /// operation steps follow only the step limit.
    mutating func push(_ step: UndoStep) {
        steps.append(step)
        if steps.count > Self.stepLimit { steps.removeFirst() }
        var retained = retainedBytes
        while retained > byteBudget,
              let oldest = steps.indices.dropLast().first(where: {
                  if case .metadata = steps[$0] { return true }
                  return false
              }) {
            retained -= steps.remove(at: oldest).retainedBytes
        }
    }

    mutating func popLast() -> UndoStep? { steps.popLast() }

    mutating func removeAll() { steps = [] }

    /// Drops the mark steps that name none of the session's files any more.
    mutating func keepMarks(ofFiles isInSession: (String) -> Bool) {
        steps.removeAll {
            guard case .metadata(_, let previous, _) = $0 else { return false }
            return !previous.contains { isInSession($0.fileID) }
        }
    }
}
