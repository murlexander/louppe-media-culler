import Foundation

/// Checking fingerprints in the background and giving recovered files their saved decisions.
extension SessionStore {
    /// Recovery verifies one file per result, and projecting each one rebuilds the
    /// whole session under a metadata sort or filter. So results apply in batches:
    /// at completion and at most one per interval, which is 100 ms or four times
    /// the last batch's cost, capped at 1 s.
    private func enqueueVerifiedContentResult(
        _ result: VerifiedContentResult, scan: UInt64, generation: UInt64
    ) {
        if let owner = pendingContentResultsOwner, owner != (scan, generation) {
            discardPendingContentResults()
        }
        pendingContentResults.append(result)
        pendingContentResultsOwner = (scan, generation)
        let now = ContinuousClock.now
        if now >= contentResultsNotBefore {
            applyVerifiedContentResults()
            return
        }
        guard pendingContentResultsWork == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingContentResultsWork = nil
            self.applyVerifiedContentResults()
        }
        pendingContentResultsWork = work
        let delay = now.duration(to: contentResultsNotBefore).components
        let milliseconds = Int(delay.seconds) * 1_000 + Int(delay.attoseconds / 1_000_000_000_000_000) + 1
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(milliseconds), execute: work)
    }

    /// Unapplied results stay pending file IDs, so a later check repeats them.
    private func discardPendingContentResults() {
        pendingContentResultsWork?.cancel()
        pendingContentResultsWork = nil
        pendingContentResults = []
        pendingContentResultsOwner = nil
    }

    private func applyVerifiedContentResults() {
        pendingContentResultsWork?.cancel()
        pendingContentResultsWork = nil
        let batch = pendingContentResults
        let owner = pendingContentResultsOwner
        pendingContentResults = []
        pendingContentResultsOwner = nil
        guard !batch.isEmpty, let owner,
              owner.scan == scanGeneration, owner.content == sessionContentGeneration,
              !isFileOperationRunning, !isPreparingForTermination,
              case .ready = phase else { return }
        let start = ContinuousClock.now
        isApplyingContentResults = true
        for entry in batch {
            let file = entry.file
            let recordIndices = entry.recordIndices
            switch entry.result {
            case .success(let verified):
                if let proof = verified.proof { sessionContentProofs[file.id] = proof }
                sessionRecoveryAttemptedIDs.formUnion(recordIndices.map { sessionRecoveryEntries[$0].id })
                applySessionRecovery(to: file, verified: verified, recordIndices: recordIndices)
                if let proof = verified.proof,
                   let current = sessionFile(forID: file.id),
                   !SessionRecoveryPolicy.isUntouched(current.metadataSnapshot),
                   sessionContentCapturedProofs[file.id]?.identity != proof.identity {
                    contentResultsNeedCheckpoint = true
                }
            case .failure:
                sessionContentFailures.insert(file.id)
            }
            sessionContentPendingFileIDs.remove(file.id)
            // Identity-only restoration queues its portable proof afterward.
            if case .success(.identity) = entry.result,
               let current = sessionFile(forID: file.id),
               !SessionRecoveryPolicy.isUntouched(current.metadataSnapshot),
               sessionContentProofs[file.id]?.identity != current.scannedIdentity {
                sessionContentPendingFileIDs.insert(file.id)
            }
        }
        isApplyingContentResults = false
        if contentResultsNeedProjection {
            contentResultsNeedProjection = false
            // A pending structural rebuild re-sorts these values itself.
            if sort.key.isReviewMetadata, !itemStructureNeedsRebuild {
                preparedIndex.rebuildPreparedSort(items, sort: sort)
            }
            applyFilter(preservingCurrent: true)
        }
        let cost = start.duration(to: .now)
        contentResultsNotBefore = ContinuousClock.now
            + max(recoveryBatchMinimumInterval, min(.seconds(1), cost * 4))
#if LOUPPE_TEST_SEAMS
        recoveryBatchesAppliedForTesting += 1
#endif
    }

    /// A unique exact physical original wins; recovery by content alone stays at
    /// the recorded path.
    func rebuildSessionRecoveryIndex() {
        var filesByIdentity: [SessionRatingIndex.PersistedIdentityKey: [String]] = [:]
        if !sessionRecoveryEntries.isEmpty {
            for item in items {
                for file in item.individualFiles {
                    if let identity = file.scannedIdentity {
                        filesByIdentity[.init(identity), default: []].append(file.id)
                    }
                }
            }
        }
        sessionRecoveryRecordIndicesByFileID = [:]
        for (index, record) in sessionRecoveryEntries.enumerated() {
            let physicalIDs = record.entry.fileIdentity.flatMap { filesByIdentity[.init($0)] } ?? []
            // A selection can't tell whether another file now holds the original,
            // so a recorded name alone proves nothing there.
            guard physicalIDs.count == 1 || fileSelection == nil else { continue }
            let fileID = physicalIDs.count == 1 ? physicalIDs[0] : record.entry.filename
            guard itemIndexByFileID[fileID] != nil else { continue }
            sessionRecoveryRecordIndicesByFileID[fileID, default: []].append(index)
            if record.resolvedFileID == nil { sessionContentPendingFileIDs.insert(fileID) }
        }
        for item in items {
            for file in item.individualFiles where !SessionRecoveryPolicy.isUntouched(file.metadataSnapshot)
                && sessionContentProofs[file.id]?.identity != file.scannedIdentity {
                sessionContentPendingFileIDs.insert(file.id)
            }
        }
    }

    func toggleSessionContentChecks() {
        sessionContentChecksPaused.toggle()
        if sessionContentChecksPaused { pauseSessionContentChecks() }
        else { startSessionContentChecks() }
    }

    func pauseSessionContentChecks() {
        discardPendingContentResults()
        sessionContentGeneration &+= 1
        sessionContentTask?.cancel()
        sessionContentTask = nil
        if case .checking = sessionContentCheck { sessionContentCheck = .paused }
    }

    func resetSessionRecovery() {
        pauseSessionContentChecks()
        cancelContentCheckpoint()
        objectWillChange.send()
        sessionRecoveryEntryStorage = []
        nestedSessionMergeSummary = nil
        if !leftOut.isEmpty { leftOut = LeftOutItems() }
        sessionContentProofs = [:]
        sessionContentCapturedProofs = [:]
        sessionContentFailures = []
        sessionRecoveryAttemptedIDs = []
        sessionRecoveryRecordIndicesByFileID = [:]
        sessionContentPendingFileIDs = []
        sessionContentCheck = .idle
        sessionContentChecksPaused = false
#if LOUPPE_TEST_SEAMS
        automaticallyRestoredSessionFiles = 0
#endif
    }

    func startSessionContentChecks() {
        // Photos decisions follow asset IDs, not file hashes.
        guard photosBatch == nil, case .ready = phase, !isFileOperationRunning,
              !isPreparingForTermination, !sessionContentChecksPaused,
              !isLegacySessionMigrationConfirmationPresented,
              sessionContentTask == nil else { return }
        let generation = sessionContentGeneration
        let scan = scanGeneration
        let pending = sessionContentPendingFileIDs
        var admitted: [PhotoFile] = []
        var planner: Task<[String], Never>?
        if pending.count <= sessionContentAdmissionTurn {
            admitted = admitSessionContentFiles(
                Self.sessionContentCheckOrder(pending, history: sessionRecoveryRecordIndicesByFileID))
            guard !admitted.isEmpty else { sessionContentCheck = .finished; return }
            sessionContentCheck = .checking(done: 0, total: admitted.count)
        } else {
            // A large cohort (Select All, Resume) is ordered off the main actor and
            // admitted in bounded turns. Until then progress shows its size, which
            // the admitted total can't exceed.
            let history = sessionRecoveryRecordIndicesByFileID
#if LOUPPE_TEST_SEAMS
            let gate = sessionContentPlanningGateForTesting
#endif
            planner = Task.detached(priority: .userInitiated) {
#if LOUPPE_TEST_SEAMS
                await gate?()
#endif
                return SessionStore.sessionContentCheckOrder(pending, history: history)
            }
            sessionContentCheck = .checking(done: 0, total: pending.count)
        }
        let lease = sourceFolderAccess?.makeIndependentAccess()
        sessionContentTask = Task { @MainActor [weak self, admitted, planner] in
            defer { lease?.stop() }
            var files = admitted
            if let planner {
                let ordered = await withTaskCancellationHandler {
                    await planner.value
                } onCancel: { planner.cancel() }
                // One background admission for the whole cohort: one per turn would
                // stall it under sustained scrolling.
                guard await ForegroundWorkCoordinator.shared.waitForBackgroundAdmission() else { return }
                var start = ordered.startIndex
                while start < ordered.endIndex {
                    if start > ordered.startIndex { await Task.yield() }
                    guard let self, self.sessionContentPassIsCurrent(scan: scan, generation: generation)
                    else { return }
                    let end = min(start + self.sessionContentAdmissionTurn, ordered.endIndex)
                    files += self.admitSessionContentFiles(ordered[start..<end])
                    start = end
                }
                guard let self, self.sessionContentPassIsCurrent(scan: scan, generation: generation) else { return }
                guard !files.isEmpty else {
                    self.sessionContentTask = nil
                    self.sessionContentCheck = .finished
                    self.startSessionContentChecks()
                    return
                }
                self.sessionContentCheck = .checking(done: 0, total: files.count)
            }
            for (offset, file) in files.enumerated() {
                guard await ForegroundWorkCoordinator.shared.waitForBackgroundAdmission(),
                      !Task.isCancelled else { return }
                guard let self, !Task.isCancelled,
                      self.scanGeneration == scan,
                      self.sessionContentGeneration == generation else { return }
                // Undo or a recovery result can make a file ineligible meanwhile.
                guard !self.admitSessionContentFiles([file.id]).isEmpty else {
                    self.sessionContentCheck = .checking(done: offset + 1, total: files.count)
                    continue
                }
                let cached = self.sessionContentProofs[file.id]
                let verify = self.sessionContentVerification
                let recordIndices = self.sessionRecoveryRecordIndicesByFileID[file.id] ?? []
                // Only an untouched file takes the old decision on identity alone.
                // One with its own decision still needs a fingerprint.
                let isPhysicalOriginal = SessionRecoveryPolicy.isUntouched(file.metadataSnapshot) && recordIndices.contains {
                    let record = self.sessionRecoveryEntries[$0]
                    return record.resolvedFileID == nil && record.entry.fileIdentity.map {
                        SessionRatingIndex.persistedIdentityMatches(expected: $0, actual: file.scannedIdentity!)
                    } == true
                }
                // Older sessions saved no fingerprint, so there is nothing to compare.
                let hasNothingToCompare = SessionRecoveryPolicy.isUntouched(file.metadataSnapshot)
                    && !recordIndices.contains {
                        self.sessionRecoveryEntries[$0].resolvedFileID == nil
                            && self.sessionRecoveryEntries[$0].entry.contentSHA256 != nil
                    }
                let isOnCamera = self.camera != nil
                let worker = Task.detached(priority: .utility) {
                    // A stand-in can't be opened, and hashing would bring the whole file over the cable.
                    if isOnCamera {
                        guard let expected = file.scannedIdentity,
                              try FileOperationJournal.captureIdentity(at: file.url) == expected else {
                            throw SessionContentVerifier.VerificationError.changedOrUnavailable
                        }
                        return SessionVerifiedFile.identity(expected)
                    }
                    if isPhysicalOriginal || hasNothingToCompare {
                        return SessionVerifiedFile.identity(
                            try await SessionContentVerificationLane.shared.validateIdentity(file))
                    }
                    return SessionVerifiedFile.content(try await verify(file, cached))
                }
                let result = await withTaskCancellationHandler {
                    await worker.result
                } onCancel: { worker.cancel() }
                guard !Task.isCancelled,
                      self.scanGeneration == scan,
                      self.sessionContentGeneration == generation,
                      !self.isFileOperationRunning,
                      !self.isPreparingForTermination,
                      case .ready = self.phase else { return }
                self.enqueueVerifiedContentResult(
                    VerifiedContentResult(file: file, result: result, recordIndices: recordIndices),
                    scan: scan, generation: generation)
                self.sessionContentCheck = .checking(done: offset + 1, total: files.count)
            }
            guard let self, self.sessionContentGeneration == generation else { return }
            self.applyVerifiedContentResults()
            self.sessionContentTask = nil
            self.sessionContentCheck = .finished
            // Fingerprints of unmarked files ride the next real save.
            if self.contentResultsNeedCheckpoint {
                self.contentResultsNeedCheckpoint = false
                self.scheduleContentCheckpoint()
            }
            // Marks restored without reading the file still need a fingerprint.
            self.startSessionContentChecks()
        }
    }

    /// Pause, file operations, folder transitions and Quit retire a pass through
    /// its generation.
    private func sessionContentPassIsCurrent(scan: UInt64, generation: UInt64) -> Bool {
        guard !Task.isCancelled, scanGeneration == scan, sessionContentGeneration == generation,
              !isFileOperationRunning, !isPreparingForTermination, case .ready = phase else { return false }
        return true
    }

    /// Ineligible IDs leave the pending set; IDs marked later wait for the next pass.
    private func admitSessionContentFiles(_ ids: some Sequence<String>) -> [PhotoFile] {
        var files: [PhotoFile] = []
        let items = self.items
        for id in ids {
            guard let index = itemIndexByFileID[id],
                  let file = Self.physicalFile(id: id, at: index, in: items), file.scannedIdentity != nil,
                  !sessionContentFailures.contains(id) else {
                sessionContentPendingFileIDs.remove(id)
                continue
            }
            let records = (sessionRecoveryRecordIndicesByFileID[id] ?? []).filter {
                sessionRecoveryEntries[$0].resolvedFileID == nil
            }
            let needsRecovery = records.contains { index in
                let record = sessionRecoveryEntries[index]
                guard !sessionRecoveryAttemptedIDs.contains(record.id) else { return false }
                return (camera == nil && (record.entry.contentSHA256 != nil
                    || SessionRecoveryPolicy.isUntouched(file.metadataSnapshot))) || record.entry.fileIdentity.map {
                    SessionRatingIndex.persistedIdentityMatches(expected: $0, actual: file.scannedIdentity!)
                } == true
            }
            if needsRecovery || (camera == nil && !SessionRecoveryPolicy.isUntouched(file.metadataSnapshot)
                && sessionContentProofs[id]?.identity != file.scannedIdentity) {
                files.append(file)
            } else {
                sessionContentPendingFileIDs.remove(id)
            }
        }
        return files
    }

    nonisolated static func sessionContentCheckOrder(
        _ pending: Set<String>, history: [String: [Int]]
    ) -> [String] {
        let ids = Array(pending)
        return sessionContentCheckOrder(ids: ids, hasRecoveryHistory: ids.map { history[$0] != nil })
            .map { ids[$0] }
    }

    /// Positions into `ids`: files with recovery history, resolved or not, first,
    /// then ascending ID. Keys are read once per file: hashing in the comparator
    /// and moving whole `PhotoFile` values took 2.7 s for 200,000 files.
    nonisolated static func sessionContentCheckOrder(ids: [String], hasRecoveryHistory: [Bool]) -> [Int] {
        precondition(ids.count == hasRecoveryHistory.count)
        var order = Array(ids.indices)
        order.sort { left, right in
            hasRecoveryHistory[left] == hasRecoveryHistory[right]
                ? ids[left] < ids[right] : hasRecoveryHistory[left]
        }
        return order
    }

    private func applySessionRecovery(
        to scannedFile: PhotoFile, verified: SessionVerifiedFile, recordIndices: [Int]
    ) {
        guard !sessionRecoveryEntries.isEmpty,
              let itemIndex = itemIndexByFileID[scannedFile.id],
              items.indices.contains(itemIndex),
              let file = items[itemIndex].individualFiles.first(where: { $0.id == scannedFile.id }),
              file.scannedIdentity == verified.identity,
              SessionRecoveryPolicy.isUntouched(file.metadataSnapshot) else { return }
        let candidates = recordIndices.filter { sessionRecoveryEntries[$0].resolvedFileID == nil }
        let physical = candidates.filter { index in
            sessionRecoveryEntries[index].entry.fileIdentity.map {
                SessionRatingIndex.persistedIdentityMatches(expected: $0, actual: verified.identity)
            } == true
        }
        let identical = candidates.filter {
            guard let digest = sessionRecoveryEntries[$0].entry.contentSHA256 else { return false }
            return digest == verified.proof?.sha256
        }
        let isSamePhoto = !physical.isEmpty || !identical.isEmpty
        let choices = !physical.isEmpty ? physical : !identical.isEmpty ? identical
            : camera != nil ? [] : candidates.filter {
                SessionRecoveryPolicy.settlesStarsOrColor(sessionRecoveryEntries[$0].entry)
            }
        // Nobody is asked: the latest marks under this name win.
        func marked(_ index: Int) -> Date {
            SessionRecoveryPolicy.lastMarked(sessionRecoveryEntries[index].entry) ?? .distantPast
        }
        guard let index = choices.max(by: { (marked($0), $0) < (marked($1), $1) }) else { return }
        let entry = sessionRecoveryEntries[index].entry
        guard isSamePhoto || SessionRecoveryPolicy.carriesStarsAndColor(entry, to: file) else { return }
        let previousState = items[itemIndex].metadataState
        file.restoreMetadata(PhotoFileMetadataSnapshot(
            fileID: file.id, rating: isSamePhoto ? Rating(rawValue: entry.rating) ?? .undecided : .undecided,
            ratedAt: isSamePhoto ? entry.ratedAt : nil, starRating: entry.stars,
            starsChangedAt: entry.starsChangedAt, colorLabel: entry.colorLabel,
            colorChangedAt: entry.colorChangedAt
        ))
        // Organization origins describe where the old file was, so a copied or
        // restored file doesn't inherit them.
        objectWillChange.send()
        // Otherwise the record waits: the original can still come back.
        if isSamePhoto {
            sessionRecoveryEntryStorage[index].resolvedFileID = file.id
#if LOUPPE_TEST_SEAMS
            automaticallyRestoredSessionFiles += 1
#endif
        }
        tally.move(from: previousState, to: items[itemIndex].metadataState)
        publishMetadataMutation(.all, affectedFileIDs: [file.id], preservingCurrent: true)
        scheduleSave()
    }
}
