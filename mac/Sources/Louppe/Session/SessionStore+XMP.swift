import Foundation

/// Metadata (XMP): conflicts and publishing sidecars.
extension SessionStore {
    /// Changes with every scan, not with marks; exact snapshots protect those.
    var xmpConflictSessionGeneration: UInt64 { scanGeneration }

    func applyXMPConflictResolutions(
        _ requests: [XMPConflictResolutionRequest]
    ) -> XMPConflictResolutionOutcome {
        struct PendingMutation {
            let conflictID: String
            let itemIndex: Int
            let destination: PhotoFile
            let previous: PhotoFileMetadataSnapshot
            let source: PhotoFileMetadataSnapshot
        }

        guard case .ready = phase,
              !isFileOperationRunning,
              !isXMPPublicationRunning else {
            return XMPConflictResolutionOutcome(
                appliedConflictIDs: [],
                staleConflictIDs: requests.filter { $0.choice != .skip }
                    .map(\.conflict.id),
                ineligibleConflictIDs: []
            )
        }

        var pending: [PendingMutation] = []
        var stale: [String] = []
        var ineligible: [String] = []

        // The planner emits one disjoint row per sidecar family. If a conflict
        // repeats or two claim the same file, reject the whole row, so that nothing
        // applies in part or swaps marks between a pair.
        let duplicateConflictIDs = Set(
            Dictionary(grouping: requests, by: { $0.conflict.id })
                .compactMap { $0.value.count > 1 ? $0.key : nil }
        )
        var conflictIDsByMemberID: [String: Set<String>] = [:]
        for request in requests where request.choice != .skip
            && request.conflict.isStructurallyResolvable {
            for member in request.conflict.members {
                conflictIDsByMemberID[member.id, default: []]
                    .insert(request.conflict.id)
            }
        }
        let overlappingConflictIDs = Set(
            conflictIDsByMemberID.values
                .filter { $0.count > 1 }
                .flatMap { $0 }
        )
        let ambiguousRequestIDs = duplicateConflictIDs
            .union(overlappingConflictIDs)
        var reportedIneligibleIDs = Set<String>()

        for request in requests {
            let conflict = request.conflict
            if ambiguousRequestIDs.contains(conflict.id) {
                if reportedIneligibleIDs.insert(conflict.id).inserted {
                    ineligible.append(conflict.id)
                }
                continue
            }
            guard request.choice != .skip else { continue }
            guard conflict.isStructurallyResolvable,
                  let raw = conflict.rawMember,
                  let jpeg = conflict.jpegMember else {
                if reportedIneligibleIDs.insert(conflict.id).inserted {
                    ineligible.append(conflict.id)
                }
                continue
            }
            guard conflict.sessionGeneration == scanGeneration else {
                stale.append(conflict.id)
                continue
            }
            let sourceMember = request.choice == .useRAW ? raw : jpeg
            let destinationMember = request.choice == .useRAW ? jpeg : raw
            guard let sourceIndex = itemIndexByFileID[sourceMember.id],
                  let destinationIndex = itemIndexByFileID[destinationMember.id],
                  items.indices.contains(sourceIndex),
                  items.indices.contains(destinationIndex),
                  let sourceFile = items[sourceIndex].individualFiles.first(
                    where: { $0.id == sourceMember.id }
                  ),
                  let destinationFile = items[destinationIndex].individualFiles.first(
                    where: { $0.id == destinationMember.id }
                  ) else {
                stale.append(conflict.id)
                continue
            }
            let currentSource = sourceFile.metadataSnapshot
            let currentDestination = destinationFile.metadataSnapshot
            guard let currentSourcePath = try? XMPExactFileSystemPath(
                    url: sourceFile.url
                  ),
                  let currentDestinationPath = try? XMPExactFileSystemPath(
                    url: destinationFile.url
                  ),
                  currentSourcePath == sourceMember.exactPath,
                  currentDestinationPath == destinationMember.exactPath,
                  currentSource == sourceMember.metadata,
                  currentDestination == destinationMember.metadata,
                  sourceFile.scannedIdentity == sourceMember.scannedIdentity,
                  destinationFile.scannedIdentity
                    == destinationMember.scannedIdentity else {
                stale.append(conflict.id)
                continue
            }
            guard currentSource.rating != currentDestination.rating
                    || currentSource.starRating
                        != currentDestination.starRating
                    || currentSource.colorLabel
                        != currentDestination.colorLabel else {
                stale.append(conflict.id)
                continue
            }
            pending.append(PendingMutation(
                conflictID: conflict.id,
                itemIndex: destinationIndex,
                destination: destinationFile,
                previous: currentDestination,
                source: currentSource
            ))
        }

        guard !pending.isEmpty else {
            return XMPConflictResolutionOutcome(
                appliedConflictIDs: [],
                staleConflictIDs: stale,
                ineligibleConflictIDs: ineligible
            )
        }

        let previousFileID = currentItemID
        undoHistory.push(.metadata(
            .all,
            pending.map(\.previous),
            previousFileID: previousFileID
        ))
        let affectedIndices = Set(pending.map(\.itemIndex))
        let previousStates = affectedIndices.map { (index: $0, state: items[$0].metadataState) }

        let changedAt = Date()
        for mutation in pending {
            if mutation.previous.rating != mutation.source.rating {
                mutation.destination.setRating(
                    mutation.source.rating,
                    ratedAt: changedAt
                )
            }
            if mutation.previous.starRating != mutation.source.starRating {
                mutation.destination.setStars(
                    mutation.source.starRating,
                    changedAt: changedAt
                )
            }
            if mutation.previous.colorLabel != mutation.source.colorLabel {
                mutation.destination.setColor(
                    mutation.source.colorLabel,
                    changedAt: changedAt
                )
            }
        }
        for previous in previousStates {
            tally.move(from: previous.state, to: items[previous.index].metadataState)
        }
        publishMetadataMutation(.all, affectedFileIDs: pending.map { $0.destination.id })
        scheduleSave()

        // The plan that described this conflict must not stay executable.
        if case .awaitingConfirmation = xmpPublicationState {
            finishXMPPublicationLifecycle()
        }
        return XMPConflictResolutionOutcome(
            appliedConflictIDs: pending.map(\.conflictID),
            staleConflictIDs: stale,
            ineligibleConflictIDs: ineligible
        )
    }

    func prepareXMPPublication(
        selected: [PhotoItem],
        profile: XMPApplicationProfile,
        visibleDecisionKeywords: Bool,
        allowExternalLabelReplacement: Bool = false
    ) {
        guard photosBatch == nil, camera == nil, !selected.isEmpty,
              !isNewFileOperationBlocked,
              case .idle = xmpPublicationState,
              case .ready = phase else { return }
        let input: XMPPublicationInput
        do {
            // Later marks can't change this plan.
            input = try XMPPublicationInput(
                items: selected,
                familyContextItems: items,
                sessionGeneration: scanGeneration,
                sourceFolder: sourceFolder,
                sourceFolderIdentity: durability.access?.folderIdentity,
                profile: profile,
                visibleDecisionKeywords: visibleDecisionKeywords,
                allowExternalLabelReplacement: allowExternalLabelReplacement
            )
        } catch {
            xmpPublicationState = .failed(error.localizedDescription)
            return
        }

        // Progress counts sidecar families, which only the planner knows.
        runXMPStep({ .preflighting(done: $0, total: $1) }, total: 0) { cancelFlag, progress in
            await XMPPublicationPlanner.preflight(input, isCancelled: { cancelFlag.isSet }, progress: progress)
        } didFinish: { store, plan in
            if let plan {
                store.xmpPublicationState = .awaitingConfirmation(plan)
            } else {
                store.finishXMPPublicationLifecycle()
            }
        }
    }

    /// Runs one cancellable step and shows its progress. If the session changed
    /// meanwhile, the whole publication ends.
    private func runXMPStep<Value: Sendable>(
        _ state: @escaping @Sendable (_ done: Int, _ total: Int) -> XMPPublicationLifecycleState, total: Int,
        work: @escaping @Sendable (CancelFlag, @escaping XMPPublicationPlanner.Progress) async -> Value,
        didFinish: @escaping @MainActor (SessionStore, Value) -> Void
    ) {
        xmpPublicationGeneration &+= 1
        let token = XMPPublicationSessionToken(generation: xmpPublicationGeneration,
                                               scanGeneration: scanGeneration, folder: sourceFolder)
        let cancelFlag = CancelFlag()
        xmpPublicationSessionToken = token
        xmpPublicationCancelFlag = cancelFlag
        xmpPublicationState = state(0, total)
        let worker = Task.detached(priority: .userInitiated) { [weak self] in
            await work(cancelFlag) { [weak self] done, total in
                Task { @MainActor [weak self] in
                    // Neither after Cancel nor after the result.
                    guard let self, self.xmpPublicationSessionToken == token,
                          self.xmpPublicationTask != nil, !cancelFlag.isSet else { return }
                    self.xmpPublicationState = state(done, total)
                }
            }
        }
        xmpPublicationTask = Task { @MainActor [weak self] in
            let value = await worker.value
            guard let self, self.xmpPublicationSessionToken == token else { return }
            self.xmpPublicationTask = nil
            self.xmpPublicationCancelFlag = nil
            guard self.matchesCurrentSession(token) else {
                self.finishXMPPublicationLifecycle()
                return
            }
            didFinish(self, value)
        }
    }

    func startXMPPublication(planID: UUID) {
        guard !isNewFileOperationBlocked,
              case .awaitingConfirmation(let plan) = xmpPublicationState,
              plan.id == planID,
              case .ready = phase else { return }
        runXMPStep({ .publishing(done: $0, total: $1) }, total: plan.publishableCount) { cancelFlag, progress in
            await XMPPublicationWorker.publish(plan, cancelFlag: cancelFlag, progress: progress)
        } didFinish: { store, result in
            store.xmpPublicationState = .finished(result)
            if store.exportJobFlow?.kind == .xmp {
                store.recordFinishedJob(.metadataXMP(result))
                store.finishHandedOffExportJob(notice: CountReportNotice(xmp: result).map(SessionStatusNotice.countReport))
            }
        }
        beginExportJob(.xmp, owner: exportFlow)
    }

    func cancelXMPPublication() {
        switch xmpPublicationState {
        case .preflighting, .publishing:
            xmpPublicationCancelFlag?.set()
            xmpPublicationState = .cancelling
        case .awaitingConfirmation, .finished, .failed:
            finishXMPPublicationLifecycle()
        case .idle, .cancelling:
            break
        }
    }

    func resetXMPPublication() {
        guard !isXMPPublicationRunning else { return }
        finishXMPPublicationLifecycle()
    }

    /// Folder transitions and Quit call this before changing session identity. An
    /// atomic replacement in progress first commits or rolls back.
    func cancelAndAwaitXMPPublication() async {
        xmpPublicationCancelFlag?.set()
        if isXMPPublicationRunning {
            xmpPublicationState = .cancelling
        }
        let task = xmpPublicationTask
        await task?.value
        finishXMPPublicationLifecycle()
        // A folder change or Quit also drops an XMP report not yet shown.
        if isExportResultPending, exportFlow?.mode == .metadataXMP { endExportFlow() }
    }

    private func matchesCurrentSession(
        _ token: XMPPublicationSessionToken
    ) -> Bool {
        token.scanGeneration == scanGeneration
            && token.folder?.standardizedFileURL
                == sourceFolder?.standardizedFileURL
    }

    func finishXMPPublicationLifecycle() {
        xmpPublicationGeneration &+= 1
        xmpPublicationCancelFlag = nil
        xmpPublicationTask = nil
        xmpPublicationSessionToken = nil
        xmpPublicationState = .idle
        if exportJobFlow?.kind == .xmp {
            endExportJobFlow()
            if exportFlow?.isHandedOff == true { endExportFlow() }
        }
    }
}
