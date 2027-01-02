import Foundation

/// Undoing the last step.
extension SessionStore {
    var canUndo: Bool {
        _ = reviewStateRevision
        return hasUndoStep
    }

    var hasUndoStep: Bool {
        switch undoHistory.steps.last {
        case nil: false
        case .metadata: !isFileOperationRunning
        // Moves files, so it also waits for recovery and for Metadata (XMP).
        case .cleanUp, .organization: !isNewFileOperationBlocked
        }
    }

    func undo() {
        guard canUndo, let step = undoHistory.popLast() else { return }
        // The selection would no longer mean what it was made for.
        clearSelection()
        switch step {
        case .metadata(let dimension, let changes, let previousFileID):
            let items = self.items
            let indexedChanges: [(index: Int, previous: PhotoFileMetadataSnapshot)] = changes.compactMap {
                guard let index = itemIndexByFileID[$0.fileID], items.indices.contains(index) else { return nil }
                return (index, $0)
            }
            // States before this Undo. Dense marks avoid three hashed maps per file.
            var isAffected = [Bool](repeating: false, count: items.count)
            var affected: [(index: Int, state: PhotoItemMetadataState)] = []
            for (index, _) in indexedChanges where !isAffected[index] {
                isAffected[index] = true
                affected.append((index, items[index].metadataState))
            }
            for (index, previous) in indexedChanges {
                items[index].restoreMetadata(previous, dimension)
            }
            // Each item's decision as just read back; the counts below reuse it.
            var restoredDecisions: [PhotoItemRatingState] = []
            if dimension.contains(.decision) { restoredDecisions.reserveCapacity(affected.count) }
            for (index, previous) in affected {
                if dimension == .decision {
                    let restored = items[index].ratingState
                    restoredDecisions.append(restored)
                    tally.move(from: previous.decision, to: restored)
                } else {
                    let restored = items[index].metadataState
                    if dimension == .all { restoredDecisions.append(restored.decision) }
                    tally.move(from: previous, to: restored)
                }
            }
            restoreCurrent(previousFileID.flatMap { itemIndexByFileID[$0] }, fallbackIndex: currentIndex)
            if !indexedChanges.isEmpty {
                let changedIDs = indexedChanges.map(\.previous.fileID)
                for id in changedIDs {
                    // Only files with recovery history need the untouched check.
                    guard let records = sessionRecoveryRecordIndicesByFileID[id],
                          let file = sessionFile(forID: id),
                          SessionRecoveryPolicy.isUntouched(file.metadataSnapshot) else { continue }
                    // Keep older decisions as history: a pending check must not
                    // reverse this Undo.
                    for index in records
                        where sessionRecoveryEntries[index].resolvedFileID == nil {
                        objectWillChange.send()
                        sessionRecoveryEntryStorage[index].resolvedFileID = id
                    }
                }
                publishMetadataMutation(
                    dimension, affectedFileIDs: changedIDs,
                    knownDecisions: restoredDecisions.isEmpty || undoRereadsDecisions ? nil
                        : KnownDecisions(itemIndices: affected.map(\.index), states: restoredDecisions))
            } else {
                objectWillChange.send() // None of its files is left, but the step is gone.
            }
            scheduleSave()
        case .cleanUp(
            let removed,
            let previousItemID,
            let previousIndex,
            let pairComponents
        ):
            undoCleanUp(
                removed,
                previousItemID: previousItemID,
                previousIndex: previousIndex,
                pairComponents: pairComponents
            )
        case .organization(let record):
            undoSourceOrganization(record)
        }
    }
}
