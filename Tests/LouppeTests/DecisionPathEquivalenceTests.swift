import CryptoKit
import XCTest
@testable import Louppe

/// Differential checks for the decision-path speedups: each optimized path is
/// compared with the computation it replaced or with a full recount.
@MainActor
final class DecisionPathEquivalenceTests: XCTestCase {
    // MARK: - Proof-queue order

    /// The previous comparator, verbatim apart from the history lookup source.
    private func previousProofOrder(_ ids: [String], history: Set<String>) -> [String] {
        ids.sorted {
            let left = history.contains($0)
            let right = history.contains($1)
            return left == right ? $0 < $1 : left
        }
    }

    func testProofOrderMatchesThePreviousComparatorAcrossVariedIDs() {
        let folders = ["", "A/", "a/", "A/B/", "Z/", "2026-10-01/", "2026-10-1/", "%C3%A9t%C3%A9/",
                       "e%CC%81/", "B%20C/", "\u{E9}/", "~/", "A%2FB/"]
        let stems = ["IMG_1", "IMG_10", "IMG_2", "img_1", "a", "a.", "A", "DSCF0001", "DSCF0001 ",
                     "%25", "\u{1F600}", "\u{C5}", "Z", "0", ""]
        let extensions = [".RAF", ".JPG", ".jpg", ".NEF", ".HEIC", ""]
        var random = Generator(state: 0xA1D06)
        for round in 0..<60 {
            let size = round == 0 ? 0 : random.next(round < 30 ? 40 : 900)
            // Session IDs are unique; a Set also removes canonically equal spellings.
            var unique = Set<String>()
            while unique.count < size {
                unique.insert(folders[random.next(folders.count)] + stems[random.next(stems.count)]
                    + extensions[random.next(extensions.count)] + (random.next(4) == 0 ? "\(random.next(50))" : ""))
                if unique.count < size, random.next(3) == 0 { break }
            }
            var ids = Array(unique)
            ids.shuffle(using: &random)
            // Ties within each priority class, all-history and no-history rounds.
            let historyShare = [0, 1, 2, 4][round % 4]
            let flags = ids.map { _ in historyShare == 1 || (historyShare > 1 && random.next(historyShare) == 0) }
            let history = Set(zip(ids, flags).filter(\.1).map(\.0))
            let order = SessionStore.sessionContentCheckOrder(ids: ids, hasRecoveryHistory: flags)
            XCTAssertEqual(order.map { ids[$0] }, previousProofOrder(ids, history: history), "round \(round)")
            XCTAssertEqual(Set(order).count, ids.count)
            // The off-main planner orders the pending set by history membership.
            let historyMap = Dictionary(uniqueKeysWithValues: history.map { ($0, [0]) })
            XCTAssertEqual(SessionStore.sessionContentCheckOrder(Set(ids), history: historyMap),
                           previousProofOrder(ids, history: history), "round \(round) planner")
        }
    }

    /// End to end: a replaced copy with saved history is proven before the
    /// rated files, which follow exact ID order across folders and pairs.
    func testStoreVerifiesRecoveryFirstThenExactIDOrderAcrossFolders() async throws {
        let (photos, backups, names) = try await proofOrderFixture()
        let verified = VerifiedOrder()
        let store = SessionStore(
            persistence: SessionPersistence(backupDirectory: backups),
            sessionContentVerification: { file, proof in
                await verified.append(file.id)
                return try SessionContentVerifier.verify(file, knownProof: proof)
            })
        store.setRawJPEGPairingMode(.together)
        store.openFolder(photos)
        try await wait { if case .ready = store.phase { return true }; return false }
        try await wait { store.sessionContentCheck == .finished }
        let order = await verified.ids
        XCTAssertEqual(order.first, "Z.png", "recovery history is proven first")
        XCTAssertEqual(Array(order.dropFirst()), order.dropFirst().sorted(), "the rest follow exact ID order")
        XCTAssertEqual(Set(order), Set(names))
        XCTAssertEqual(store.automaticallyRestoredSessionFiles, 1)
        _ = await store.saveSessionForTermination()
        _ = await store.waitForPersistenceIdleForTesting()
        store.beginTerminationPreparation()
    }

    /// Seven files with saved decisions across folders and a RAW+JPEG pair;
    /// Z.png is an identical copy whose saved decision is history.
    private func proofOrderFixture() async throws -> (photos: URL, backups: URL, names: [String]) {
        let root = URL(fileURLWithPath: "/private/tmp/Louppe-ProofOrder-\(UUID())")
        let photos = root.appendingPathComponent("Photos")
        let backups = root.appendingPathComponent("Backups")
        try FileManager.default.createDirectory(at: photos.appendingPathComponent("sub"), withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let bytes = try Data(contentsOf: URL(fileURLWithPath: "Packaging/AppIcon/AppIcon.iconset/icon_32x32.png"))
        let names = ["Z.png", "A.png", "M.png", "sub/B.png", "sub/a.png", "PAIR.NEF", "PAIR.JPG"]
        for name in names { try bytes.write(to: photos.appendingPathComponent(name)) }
        func entry(_ name: String, rating: Rating, fingerprint: Bool = false) throws -> SessionEntry {
            let url = photos.appendingPathComponent(name)
            return SessionEntry(
                filename: name, pairedFilename: nil, rating: rating.rawValue,
                ratedAt: Date(timeIntervalSince1970: 123),
                fileIdentity: try FileOperationJournal.captureIdentity(at: url),
                contentSHA256: fingerprint
                    ? SHA256.hash(data: try Data(contentsOf: url)).map { String(format: "%02x", $0) }.joined() : nil)
        }
        let entries = try names.map { try entry($0, rating: $0 == "M.png" ? .no : .yes, fingerprint: $0 == "Z.png") }
        let saved = await SessionPersistence(backupDirectory: backups).save(
            SessionFile(version: 7, sourcePath: photos.path, scannedAt: Date(), entries: entries,
                        fileIDEncoding: .percentEncodedFileSystemPath),
            for: photos, sequence: 1)
        XCTAssertEqual(saved, .savedToSidecar)
        // Z.png becomes an identical copy: its saved decision is history.
        let z = photos.appendingPathComponent("Z.png")
        try FileManager.default.moveItem(at: z, to: root.appendingPathComponent("Original.png"))
        try bytes.write(to: z)
        return (photos, backups, names)
    }

    /// A cohort larger than one admission turn is ordered off the main actor.
    /// With its planner parked: a mark and its Undo, Pause, then Resume, which
    /// leaves the retired pass's planner to return late. One file at a time
    /// reaches the verifier, each once, recovery history first, and the
    /// decisions and history survive a reopen.
    func testParkedProofPreparationSurvivesMarkUndoPauseAndResume() async throws {
        let (photos, backups, names) = try await proofOrderFixture()
        let gate = PlanningGate()
        let verified = VerifiedOrder()
        let store = gatedProofStore(backups: backups, gate: gate, verified: verified)
        store.openFolder(photos)
        try await wait { if case .ready = store.phase { return true }; return false }
        try await waitAsync { await gate.parked == 1 }
        guard case .checking(done: 0, _) = store.sessionContentCheck else {
            return XCTFail("a parked preparation shows progress with Pause: \(store.sessionContentCheck)")
        }
        let a = try XCTUnwrap(store.items.firstIndex { $0.id == "A.png" })
        store.rate(.no, at: a)
        store.undo()
        store.toggleSessionContentChecks()
        XCTAssertEqual(store.sessionContentCheck, .paused)
        store.toggleSessionContentChecks()
        try await waitAsync { await gate.parked == 2 }
        await gate.release()
        try await wait { store.sessionContentCheck == .finished }
        let order = await verified.ids
        XCTAssertEqual(order.first, "Z.png", "recovery history is proven first")
        XCTAssertEqual(Array(order.dropFirst()), order.dropFirst().sorted(), "the rest follow exact ID order")
        XCTAssertEqual(order.sorted(), names.sorted(), "each file once: the retired planner admitted nothing")
        let concurrency = await verified.maximumInFlight
        XCTAssertEqual(concurrency, 1)
        XCTAssertEqual(store.automaticallyRestoredSessionFiles, 1)
        XCTAssertEqual(store.items[a].rating, .yes, "Undo restored the saved decision")
        _ = await store.saveSessionForTermination()
        _ = await store.waitForPersistenceIdleForTesting()
        store.beginTerminationPreparation()

        let reopened = SessionStore(persistence: SessionPersistence(backupDirectory: backups))
        reopened.openFolder(photos)
        try await wait { if case .ready = reopened.phase { return true }; return false }
        try await wait { reopened.sessionContentCheck == .finished }
        for item in reopened.items {
            XCTAssertEqual(item.rating, item.id == "M.png" ? .no : .yes, item.id)
        }
        XCTAssertEqual(reopened.sessionRecoveryEntries.compactMap(\.resolvedFileID), ["Z.png"])
        reopened.beginTerminationPreparation()
    }

    /// A same-path rescan and Close retire a parked preparation: its planner
    /// returns late without admitting or verifying anything.
    func testParkedProofPreparationRetiresOnRescanAndClose() async throws {
        let (photos, backups, names) = try await proofOrderFixture()
        let gate = PlanningGate()
        let verified = VerifiedOrder()
        let store = gatedProofStore(backups: backups, gate: gate, verified: verified)
        store.openFolder(photos)
        try await waitAsync { await gate.parked == 1 }
        store.rescan()
        XCTAssertEqual(store.sessionContentCheck, .paused)
        // Ending the transition restarts the outgoing session's pass for one
        // turn before the rescan replaces it, so the planner count after a
        // rescan is not fixed. Wait for the rescanned session's own pass,
        // which the closed gate holds in preparation, then release both.
        try await waitAsync { store.sessionContentCheck == .checking(done: 0, total: names.count) }
        await gate.release()
        try await wait { store.sessionContentCheck == .finished }
        let order = await verified.ids
        XCTAssertEqual(order.first, "Z.png")
        XCTAssertEqual(order.sorted(), names.sorted(), "only the rescanned session's pass verifies")

        await gate.arm()
        let planned = await gate.parked
        store.selectAllVisible()
        store.rate(.no)
        try await waitAsync { await gate.parked > planned }
        store.closeSession()
        try await wait { if case .welcome = store.phase { return true }; return false }
        await gate.release()
        try await Task.sleep(for: .milliseconds(300))
        let afterClose = await verified.ids
        XCTAssertEqual(afterClose, order, "a closed session's planner verifies nothing")
        XCTAssertEqual(store.sessionContentCheck, .idle)
        store.beginTerminationPreparation()
    }

    /// Under sustained foreground demand a large cohort waits for background
    /// admission once, not once per admission turn.
    func testSustainedForegroundDemandDefersACohortOnce() async throws {
        let (photos, backups, names) = try await proofOrderFixture()
        let gate = PlanningGate()
        let verified = VerifiedOrder()
        let store = gatedProofStore(backups: backups, gate: gate, verified: verified)
        store.setSessionContentAdmissionTurnForTesting(1)
        store.openFolder(photos)
        try await waitAsync { await gate.parked == 1 }
        let demand = ForegroundWorkCoordinator.shared.beginForegroundDemand()
        defer { demand.finish() }
        let released = ContinuousClock.now
        await gate.release()
        try await waitAsync { await verified.ids.isEmpty == false }
        // One 750 ms deferral for the cohort and one before the first proof;
        // seven one-file turns each deferred would take about 6 s.
        let elapsed = ContinuousClock.now - released
        XCTAssertLessThan(elapsed, .milliseconds(2_500), "\(elapsed)")
        demand.finish()
        try await wait { store.sessionContentCheck == .finished }
        let order = await verified.ids
        XCTAssertEqual(order.sorted(), names.sorted())
        store.beginTerminationPreparation()
    }

    /// Undo after admission makes the queued files ineligible: none is read
    /// after the one already in flight, and the check still finishes.
    func testUndoAfterAdmissionSkipsQueuedFiles() async throws {
        let root = URL(fileURLWithPath: "/private/tmp/Louppe-ProofUndo-\(UUID())")
        let photos = root.appendingPathComponent("Photos")
        try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let bytes = try Data(contentsOf: URL(fileURLWithPath: "Packaging/AppIcon/AppIcon.iconset/icon_32x32.png"))
        for name in ["A.png", "B.png", "C.png", "D.png", "E.png", "F.png"] {
            try bytes.write(to: photos.appendingPathComponent(name))
        }
        let gate = PlanningGate()
        let verified = VerifiedOrder()
        let store = SessionStore(
            persistence: SessionPersistence(backupDirectory: root.appendingPathComponent("Backups")),
            sessionContentVerification: { file, proof in
                await verified.enter(file.id)
                await gate.wait()
                let result = Result { try SessionContentVerifier.verify(file, knownProof: proof) }
                await verified.leave()
                return try result.get()
            })
        store.setSessionContentAdmissionTurnForTesting(2)
        store.openFolder(photos)
        try await wait { if case .ready = store.phase { return true }; return false }
        try await wait { store.sessionContentCheck == .finished }
        store.selectAllVisible()
        store.rate(.yes)
        // Every turn is admitted once the first file reaches the verifier.
        try await waitAsync { await gate.parked == 1 }
        XCTAssertEqual(store.sessionContentCheck, .checking(done: 0, total: 6))
        store.undo()
        await gate.release()
        try await wait { store.sessionContentCheck == .finished }
        let read = await verified.ids
        XCTAssertEqual(read.count, 1, "only the file already in flight was read: \(read)")
        XCTAssertTrue(store.items.allSatisfy { $0.ratingState == .undecided })
        store.beginTerminationPreparation()
    }

    private func gatedProofStore(backups: URL, gate: PlanningGate, verified: VerifiedOrder) -> SessionStore {
        let store = SessionStore(
            persistence: SessionPersistence(backupDirectory: backups),
            sessionContentVerification: { file, proof in
                await verified.enter(file.id)
                let result = Result { try SessionContentVerifier.verify(file, knownProof: proof) }
                await verified.leave()
                return try result.get()
            })
        store.setSessionContentAdmissionTurnForTesting(2)
        store.sessionContentPlanningGateForTesting = { await gate.wait() }
        store.setRawJPEGPairingMode(.together)
        return store
    }

    private func waitAsync(_ condition: () async -> Bool, file: StaticString = #filePath,
                           line: UInt = #line) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while await !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        let satisfied = await condition()
        XCTAssertTrue(satisfied, file: file, line: line)
    }

    // MARK: - Counts from the known decision

    /// Marks, toggle-offs, tile/badge batches, Undo and re-marks over pairs,
    /// cross-folder pairs, HEIF companions, Mixed pairs and scoped selections:
    /// every incremental counter equals a full recount after each step, and
    /// each mark stamps one time on every target file.
    func testBatchDecisionCountersMatchAFullRecountTogetherAndSeparate() throws {
        for separate in [false, true] {
            let root = try disposableRoot()
            let (store, cleanup) = makeStore(countersFixture(root: root, separate: separate), root: root)
            defer { cleanup() }
            store.replaceArchiveFolderIndex(ArchiveFolderIndex(root: root, directories: [], items: store.items))
            _ = store.archiveFolderProgress // Built on first use; then maintained per decision.
            XCTAssertEqual(store.decisionCounterMismatchesForTesting, [])
            var random = Generator(state: separate ? 0x5E9A : 0x70CE)
            let ratings: [Rating] = [.yes, .no, .undecided]
            let count = store.items.count
            for step in 0..<500 {
                let before = store.items.map(\.metadataSnapshots)
                let start = Date()
                var stampsTargets: [Int] = []
                switch random.next(14) {
                case 0, 1, 2:
                    store.setSelection(Set((0..<random.next(count)).map { _ in random.next(count) }))
                    stampsTargets = store.effectiveSelection.sorted()
                    store.rate(ratings[random.next(3)])
                case 3:
                    store.selectAllVisible()
                    stampsTargets = store.effectiveSelection.sorted()
                    store.rate(random.next(2) == 0 ? .yes : .no) // Repeats toggle off.
                case 4:
                    let index = random.next(count)
                    store.setSelection(Set((0..<6).map { _ in random.next(count) }).union([index]))
                    stampsTargets = store.selectedIndices.count > 1 && store.selectedIndices.contains(index)
                        ? store.selectedIndices.sorted() : [index]
                    store.rate(ratings[random.next(2)], at: index)
                case 5:
                    let index = random.next(count)
                    store.setSelection(Set((0..<6).map { _ in random.next(count) }).union([index]))
                    stampsTargets = store.selectedIndices.count > 1 && store.selectedIndices.contains(index)
                        ? store.selectedIndices.sorted() : [index]
                    store.toggleRating(at: index)
                case 6, 7:
                    store.undo()
                case 8:
                    store.selectArchiveFolder(["", "A", "B", "A/C"][random.next(4)])
                case 9:
                    store.setArchiveIncludesDescendants(random.next(2) == 0)
                case 10:
                    store.filter.excludedDecisionStates = [[], [.yes], [.undecided], [.mixed]][random.next(4)]
                    store.flushPendingFilter()
                case 11:
                    store.setSelection([])
                    store.currentIndex = store.visibleIndices.isEmpty ? 0 : store.visibleIndices[random.next(store.visibleIndices.count)]
                    stampsTargets = store.effectiveSelection.sorted()
                    store.rate(ratings[random.next(2)])
                case 12:
                    store.setStarRating(random.next(2) == 0 ? .two : nil)
                default:
                    store.clearAllRatings()
                }
                XCTAssertEqual(store.decisionCounterMismatchesForTesting, [], "step \(step), separate \(separate)")
                // Any target whose files changed got exactly one new stamp, shared by both files.
                for index in stampsTargets where store.items.indices.contains(index)
                    && store.items[index].metadataSnapshots != before[index] {
                    let stamps = Set(store.items[index].metadataSnapshots.map(\.ratedAt))
                    XCTAssertEqual(stamps.count, 1, "step \(step)")
                    XCTAssertTrue(stamps.allSatisfy { $0.map { $0 >= start } ?? false }, "step \(step)")
                }
            }
            // Undo walks every retained step back to the opening state exactly.
            while store.canUndo { store.undo() }
            XCTAssertEqual(store.decisionCounterMismatchesForTesting, [])
        }
    }

    /// Undo hands each item's read-back decision to the Clean Up, scoped and
    /// folder-progress counts. It runs in lockstep with a store that maps and
    /// re-reads every changed file instead (the previous behavior), over
    /// pairs, cross-folder pairs (progress in both parents), HEIF companions,
    /// Mixed pairs, partial Clear All snapshots, stars-only steps, pending
    /// recovery history, and sorting, grouping, filtering and scope changes
    /// between an edit and its Undo. Each Undo must restore every file's exact
    /// snapshot, timestamps included.
    func testUndoCountsFromReadBackDecisionsMatchARereadReference() throws {
        for separate in [false, true] {
            let root = try disposableRoot()
            let (fast, cleanFast) = makeStore(countersFixture(root: root, separate: separate), root: root)
            let (reference, cleanReference) = makeStore(countersFixture(root: root, separate: separate), root: root)
            defer { cleanFast(); cleanReference() }
            reference.undoRereadsDecisionsForTesting = true
            let fileIDs = fast.items.flatMap { $0.individualFiles.map(\.id) }
            // Saved history on every fourth file waits for its content check.
            let history = fileIDs.enumerated().filter { $0.offset % 4 == 0 }.map {
                SessionRecoveryEntry(entry: SessionEntry(filename: $0.element, pairedFilename: nil,
                                                         rating: Rating.yes.rawValue,
                                                         ratedAt: Date(timeIntervalSince1970: 7)))
            }
            for store in [fast, reference] {
                store.replaceArchiveFolderIndex(ArchiveFolderIndex(root: root, directories: [], items: store.items))
                _ = store.archiveFolderProgress
                store.replaceSessionRecoveryEntriesForTesting(history)
            }
            XCTAssertEqual(fast.sessionRecoveryEntries.count, history.count)
            var snapshotsBeforeStep: [ObjectIdentifier: [[[PhotoFileMetadataSnapshot]]]] = [:]
            var random = Generator(state: separate ? 0x0DD5 : 0x1E55)
            let ratings: [Rating] = [.yes, .no, .undecided]
            let keys: [PhotoSort.Key] = [.captureDate, .decision, .fileType, .subfolder, .name]
            let filters: [Set<PhotoItemRatingState>] = [[], [.no], [.yes], [.undecided], [.mixed]]
            var undos = 0
            for step in 0..<500 {
                let visible = fast.visibleIndices
                let pick = visible.isEmpty ? 0 : visible[random.next(visible.count)]
                let subset = Set((0..<random.next(14)).compactMap { _ in
                    visible.isEmpty ? nil : visible[random.next(visible.count)]
                })
                let operation = random.next(19)
                let rating = ratings[random.next(3)]
                let flag = random.next(2) == 0
                let key = keys[random.next(keys.count)]
                let filter = filters[random.next(filters.count)]
                let folder = ["", "A", "B", "A/C"][random.next(4)]
                let fastGeneral = fast.generalDecisionPublicationsForTesting
                for store in [fast, reference] {
                    let stepsBefore = store.undoStepCountForTesting
                    let before = store.items.map(\.metadataSnapshots)
                    switch operation {
                    case 0, 1, 2:
                        store.setSelection(subset)
                        store.rate(rating)
                    case 3:
                        store.selectAllVisible()
                        store.rate(flag ? .yes : .no) // Repeats toggle off.
                    case 4: store.rate(rating, at: pick)
                    case 5: store.toggleRating(at: pick)
                    case 6, 7, 8: store.undo()
                    case 9: store.clearAllRatings()
                    case 10: store.setStarRating(flag ? .two : nil)
                    case 11: store.sort = PhotoSort(key: key, ascending: flag)
                    case 12: store.isGroupingEnabled = flag
                    case 13:
                        store.filter.excludedDecisionStates = filter
                        store.flushPendingFilter()
                    case 14: store.selectArchiveFolder(folder)
                    case 15: store.setArchiveIncludesDescendants(flag)
                    case 16: store.filter.searchText = flag ? "" : "Y" // Pending until the next decision.
                    case 17: store.setIndex(pick)
                    default: store.setSelection([])
                    }
                    let id = ObjectIdentifier(store)
                    let stepsAfter = store.undoStepCountForTesting
                    if stepsAfter == stepsBefore + 1 {
                        snapshotsBeforeStep[id, default: []].append(before)
                    } else if stepsAfter == stepsBefore - 1 {
                        let expected = snapshotsBeforeStep[id]?.popLast()
                        XCTAssertEqual(store.items.map(\.metadataSnapshots), expected,
                                       "Undo restores exact snapshots, step \(step), separate \(separate)")
                    } else {
                        XCTAssertEqual(stepsAfter, stepsBefore, "step \(step)")
                    }
                }
                if operation == 6 || operation == 7 || operation == 8 {
                    undos += 1
                    XCTAssertEqual(fast.generalDecisionPublicationsForTesting, fastGeneral,
                                   "Undo reuses read-back decisions, step \(step)")
                }
                assertSameUndoState(fast, reference, root: root, "step \(step), separate \(separate), operation \(operation)")
            }
            while fast.canUndo {
                fast.undo()
                reference.undo()
                assertSameUndoState(fast, reference, root: root, "final Undo, separate \(separate)")
            }
            XCTAssertEqual(fast.items.map(\.metadataSnapshots), countersFixture(root: root, separate: separate)
                .map(\.metadataSnapshots), "every step undone returns to the opening snapshots")
            XCTAssertGreaterThan(undos, 50)
            XCTAssertGreaterThan(reference.generalDecisionPublicationsForTesting,
                                 fast.generalDecisionPublicationsForTesting + 50,
                                 "the reference must re-read on Undo")
            XCTAssertTrue(fast.sessionRecoveryEntries.contains { $0.resolvedFileID != nil },
                          "an Undo to an untouched file must resolve pending history")
        }
    }

    private func assertSameUndoState(_ fast: SessionStore, _ reference: SessionStore, root: URL, _ message: String,
                                     file: StaticString = #filePath, line: UInt = #line) {
        // Decision stamps differ between the stores by microseconds; values
        // and stamp presence must match. Undo stamps are checked per store.
        func values(_ store: SessionStore) -> [[String]] {
            store.items.map { $0.metadataSnapshots.map {
                "\($0.fileID) \($0.rating) \($0.ratedAt == nil) \(String(describing: $0.starRating)) "
                    + "\($0.starsChangedAt == nil) \(String(describing: $0.colorLabel)) \($0.colorChangedAt == nil)"
            } }
        }
        XCTAssertEqual(values(fast), values(reference), message, file: file, line: line)
        assertSameReview(fast, reference, message, file: file, line: line)
        XCTAssertEqual(reference.decisionCounterMismatchesForTesting, [], message, file: file, line: line)
        XCTAssertEqual([fast.yesCount, fast.noCount, fast.mixedCount, fast.ratedCount],
                       [reference.yesCount, reference.noCount, reference.mixedCount, reference.ratedCount],
                       message, file: file, line: line)
        XCTAssertEqual([fast.archiveYesCount, fast.archiveNoCount, fast.archiveMixedCount, fast.archiveScopeCount],
                       [reference.archiveYesCount, reference.archiveNoCount, reference.archiveMixedCount,
                        reference.archiveScopeCount], message, file: file, line: line)
        for scope in [CleanUpScope.all, .filtered, .selected] {
            XCTAssertEqual(fast.cleanUpScopeCount(for: scope), reference.cleanUpScopeCount(for: scope),
                           "\(message), \(scope)", file: file, line: line)
        }
        XCTAssertEqual(fast.archiveFolderProgressRevision, reference.archiveFolderProgressRevision, message,
                       file: file, line: line)
        if let index = fast.archiveFolderIndex, let referenceIndex = reference.archiveFolderIndex {
            let fastProgress = fast.archiveFolderProgress, referenceProgress = reference.archiveFolderProgress
            XCTAssertEqual(index.orderedFolderIDs.map { fastProgress?.directReviewedCount(for: $0, index: index) },
                           referenceIndex.orderedFolderIDs.map {
                               referenceProgress?.directReviewedCount(for: $0, index: referenceIndex)
                           }, message, file: file, line: line)
        }
        XCTAssertEqual(fast.sessionRecoveryEntries.map(\.resolvedFileID),
                       reference.sessionRecoveryEntries.map(\.resolvedFileID), message, file: file, line: line)
    }

    // MARK: - Decision-filter membership

    /// A store that keeps an unchanged projection runs in lockstep with one
    /// that re-projects after every decision (the previous behavior): visible
    /// order, date groups and titles, selection, current item, decisions and
    /// Clean Up availability must match after each step. Covers single and
    /// batch marks, toggle-off, tile and badge batches, Undo, partial and full
    /// selections, pending search, grouping on and off, archive scopes, and
    /// advancing from the old order.
    func testKeptDecisionProjectionMatchesAFullReprojection() throws {
        for advances in [false, true] {
            let root = try disposableRoot()
            let (fast, cleanFast) = makeStore(membershipFixture(root: root), root: root, advances: advances)
            let (reference, cleanReference) = makeStore(membershipFixture(root: root), root: root, advances: advances)
            defer { cleanFast(); cleanReference() }
            reference.reprojectsEveryDecisionForTesting = true
            for store in [fast, reference] {
                store.replaceArchiveFolderIndex(ArchiveFolderIndex(root: root, directories: [], items: store.items))
                store.filter.excludedDecisionStates = [.no]
                store.flushPendingFilter()
            }
            var random = Generator(state: advances ? 0xAD7 : 0x57A7)
            let filters: [Set<PhotoItemRatingState>] = [[.no], [.yes], [.undecided], [.mixed], [.no, .mixed],
                                                        [.yes, .no, .mixed]]
            let ratings: [Rating] = [.yes, .no, .undecided]
            for step in 0..<600 {
                let visible = fast.visibleIndices
                let pick = visible.isEmpty ? 0 : visible[random.next(visible.count)]
                let subset = Set((0..<random.next(12)).compactMap { _ in visible.isEmpty ? nil : visible[random.next(visible.count)] })
                let operation = random.next(16)
                let rating = ratings[random.next(operation < 6 ? 2 : 3)]
                let filter = filters[random.next(filters.count)]
                let flag = random.next(2) == 0
                let folder = ["", "A", "B"][random.next(3)]
                for store in [fast, reference] {
                    switch operation {
                    case 0, 1, 2: store.rate(rating) // Current item or explicit selection.
                    case 3, 4:
                        store.setSelection(subset)
                        store.rate(rating)
                    case 5:
                        store.selectAllVisible()
                        store.rate(rating)
                    case 6: store.rate(rating, at: pick)
                    case 7: store.toggleRating(at: pick)
                    case 8: store.undo()
                    case 9:
                        store.filter.excludedDecisionStates = filter
                        store.flushPendingFilter()
                    case 10: store.filter.searchText = flag ? "" : "R2" // Pending until the next decision.
                    case 11: store.isGroupingEnabled = flag
                    case 12: store.setIndex(pick)
                    case 13: store.setSelection(subset)
                    case 14: store.selectArchiveFolder(folder)
                    default: store.setSelection([])
                    }
                }
                assertSameReview(fast, reference, "step \(step), advances \(advances), operation \(operation)")
            }
            XCTAssertGreaterThan(fast.keptDecisionProjectionsForTesting, 50, "the kept projection must be exercised")
            XCTAssertEqual(reference.keptDecisionProjectionsForTesting, 0)
        }
    }

    /// Unmarked filter + F changes membership: the photo must leave at once.
    func testUnmarkedFilterDecisionStillReprojects() throws {
        let root = try disposableRoot()
        let (store, cleanup) = makeStore(membershipFixture(root: root), root: root, advances: false)
        defer { cleanup() }
        store.filter.excludedDecisionStates = [.yes, .no, .mixed]
        store.flushPendingFilter()
        let unmarked = try XCTUnwrap(store.visibleIndices.first)
        store.setIndex(unmarked)
        let visibleCount = store.visibleIndices.count
        store.rate(.yes)
        XCTAssertEqual(store.keptDecisionProjectionsForTesting, 0)
        XCTAssertNil(store.visiblePosition(ofItem: unmarked))
        XCTAssertEqual(store.visibleIndices.count, visibleCount - 1)
        XCTAssertNotNil(store.visiblePosition(ofItem: store.currentIndex))
        XCTAssertEqual(store.decisionCounterMismatchesForTesting, [])
        // A No → Yes edit under the same filter keeps membership (both hidden).
        store.undo()
        XCTAssertEqual(store.visibleIndices.count, visibleCount)
    }

    /// Paced cue evidence and pending search are projected, not skipped.
    /// A date range resolves whole days in the current calendar. After a
    /// time zone change, a decision must re-project, not keep stale bounds.
    func testTimeZoneChangeUnderADateRangeReprojects() throws {
        let original = NSTimeZone.default
        defer { NSTimeZone.default = original }
        NSTimeZone.default = TimeZone(identifier: "UTC")!
        let root = try disposableRoot()
        let base = 1_790_000_000.0 // Hourly items across two UTC days.
        let items = (0..<48).map { hour in
            PhotoItem(primaryFile: PhotoFile(
                id: "H\(hour).JPG", url: root.appendingPathComponent("H\(hour).JPG"),
                captureDate: Date(timeIntervalSince1970: base + Double(hour * 3_600)),
                cameraModel: nil, lensModel: nil, fileSize: 1))
        }
        let (store, cleanup) = makeStore(items, root: root)
        defer { cleanup() }
        store.filter.excludedDecisionStates = [.no]
        store.filter.dateEnabled = true
        store.filter.dateMode = .range
        store.filter.dateFrom = Date(timeIntervalSince1970: base + 12 * 3_600)
        store.filter.dateTo = store.filter.dateFrom
        store.applyFilter()
        let utcVisible = store.visibleIndices
        XCTAssertFalse(utcVisible.isEmpty)
        NSTimeZone.default = TimeZone(identifier: "Pacific/Kiritimati")! // UTC+14
        var fresh = PreparedSessionIndex()
        fresh.rebuildItems(store.items, sort: store.sort)
        fresh.applyFilter(store.filter, to: store.items, sort: store.sort, isGroupingEnabled: store.isGroupingEnabled)
        XCTAssertNotEqual(fresh.visibleIndices, utcVisible, "the fixture must straddle the shifted day")
        store.setIndex(try XCTUnwrap(utcVisible.first))
        store.rate(.yes) // Undecided → Yes keeps decision-filter membership.
        XCTAssertEqual(store.keptDecisionProjectionsForTesting, 0)
        fresh.applyFilter(store.filter, to: store.items, sort: store.sort, isGroupingEnabled: store.isGroupingEnabled)
        XCTAssertEqual(store.visibleIndices, fresh.visibleIndices)
        // With the calendar unchanged since that projection, the shortcut applies again.
        store.setIndex(try XCTUnwrap(store.visibleIndices.first { store.items[$0].ratingState == .undecided }))
        store.rate(.yes)
        XCTAssertEqual(store.keptDecisionProjectionsForTesting, 1)
    }

    func testPendingCueProjectionAndSearchAreNotSkipped() throws {
        let root = try disposableRoot()
        let (store, cleanup) = makeStore(membershipFixture(root: root), root: root, advances: false)
        defer { cleanup() }
        store.filter.excludedDecisionStates = [.no]
        store.flushPendingFilter()
        store.setIndex(try XCTUnwrap(store.visibleIndices.first { store.items[$0].ratingState == .undecided }))
        store.markQualityCueFilterStaleForTesting()
        store.rate(.yes)
        XCTAssertEqual(store.keptDecisionProjectionsForTesting, 0, "a stale cue projection takes the full path")
        // Search typed just before the decision is applied first, then kept.
        let unsearched = store.visibleIndices.count
        store.filter.searchText = "R2"
        let target = try XCTUnwrap(store.visibleIndices.first { store.items[$0].ratingState == .undecided })
        store.rate(.yes, at: target)
        XCTAssertEqual(store.keptDecisionProjectionsForTesting, 1)
        XCTAssertLessThan(store.visibleIndices.count, unsearched, "the search applied before the decision")
        var fresh = PreparedSessionIndex()
        fresh.rebuildItems(store.items, sort: store.sort)
        fresh.applyFilter(store.filter, to: store.items, sort: store.sort, isGroupingEnabled: store.isGroupingEnabled)
        XCTAssertEqual(store.visibleIndices, fresh.visibleIndices)
    }

    // MARK: - Marks and summary of a selection

    /// Info keeps the marks a selection shares. After every way to change a
    /// mark, the selection or the photos, they equal a read of each photo.
    func testMarksOfASelectionMatchAReadOfEveryPhoto() throws {
        for separate in [false, true] {
            let root = try disposableRoot()
            let (store, cleanup) = makeStore(countersFixture(root: root, separate: separate), root: root)
            defer { cleanup() }
            store.replaceArchiveFolderIndex(ArchiveFolderIndex(root: root, directories: [], items: store.items))
            var random = Generator(state: separate ? 0x3A7E : 0x1CE5)
            let ratings: [Rating] = [.yes, .no, .undecided]
            let stars: [StarRating?] = [.one, .four, nil]
            let labels: [PhotoColorLabel?] = [.red, .blue, nil]
            var held = 0, uniform = 0
            for step in 0..<1_500 {
                let count = store.items.count, pick = random.next(count), other = random.next(count)
                let flag = random.next(2) == 0
                let marksBefore = Self.marksOfEveryPhoto(store), selectionBefore = store.selectedIndices
                switch random.next(20) {
                case 0: store.setSelection(Set((0..<random.next(6)).map { _ in random.next(count) }))
                case 1: store.selectAllVisible()
                case 2: store.toggleSelection(of: pick)
                case 3: store.rate(ratings[random.next(3)])
                case 4: store.rate(ratings[random.next(3)], at: pick)
                case 5: store.toggleRating(at: pick)
                case 6: store.rate(ratings[random.next(3)], all: [pick, other]) // A map pin's own photos.
                case 7: store.setStarRating(stars[random.next(3)])
                case 8: store.setStarRating(stars[random.next(3)], at: pick)
                case 9: store.setColorLabel(labels[random.next(3)])
                case 10: store.setColorLabel(labels[random.next(3)], at: pick)
                case 11: store.undo()
                case 12: if random.next(6) == 0 { store.clearAllRatings() }
                case 13: if random.next(6) == 0 { store.clearStarsAndLabels() }
                case 14:
                    store.filter.excludedDecisionStates = [[], [.yes], [.undecided], [.mixed]][random.next(4)]
                    if flag { store.flushPendingFilter() }
                case 15: store.filter.excludedStarStates = flag ? [] : [.stars(.one)]
                case 16: store.selectArchiveFolder(["", "A", "B", "A/C"][random.next(4)])
                case 17: // Read from disk again: same place, other marks.
                    store.items[pick] = PhotoItem(primaryFile: PhotoFile(
                        id: store.items[pick].id, url: store.items[pick].primaryURL, captureDate: nil, cameraModel: nil,
                        lensModel: nil, fileSize: 1, rating: ratings[random.next(3)], starRating: stars[random.next(3)],
                        colorLabel: labels[random.next(3)]))
                case 18: store.items.swapAt(pick, other)
                default: if count > 30, random.next(4) == 0 { store.items.remove(at: pick) }
                }
                let expected = Self.marksOfEveryPhoto(store)
                XCTAssertEqual(store.effectiveDecisionState, expected.decision, "step \(step), separate \(separate)")
                XCTAssertEqual(store.effectiveStarRatingState, expected.stars, "step \(step), separate \(separate)")
                XCTAssertEqual(store.effectiveColorLabelState, expected.color, "step \(step), separate \(separate)")
                if store.selectedIndices.count > 1 {
                    let selected = store.selectedIndices.filter { store.items.indices.contains($0) }.map { store.items[$0] }
                    XCTAssertEqual(store.multiSelectionSummary, selected.count > 1 ? PhotoSelectionSummary(items: selected) : nil)
                    if store.selectedIndices == selectionBefore, expected != marksBefore { held += 1 }
                    if !expected.isMixedThroughout { uniform += 1 }
                }
                if store.items.count != count || step.isMultiple(of: 50) {
                    store.rebuildDerivedDataForTesting(sourceFolder: root)
                }
            }
            XCTAssertGreaterThan(held, 60, "marks changed under a held selection")
            XCTAssertGreaterThan(uniform, 200)
        }
    }

    /// The previous computation: every selected photo, one value at a time.
    private static func marksOfEveryPhoto(_ store: SessionStore) -> PhotoItemMetadataState {
        func common<Value: Equatable>(_ keyPath: KeyPath<PhotoItem, Value>, empty: Value, mixed: Value) -> Value {
            var first: Value?
            for index in store.effectiveSelection where store.items.indices.contains(index) {
                let value = store.items[index][keyPath: keyPath]
                if let first {
                    if value != first { return mixed }
                } else {
                    first = value
                }
            }
            return first ?? empty
        }
        return PhotoItemMetadataState(decision: common(\.ratingState, empty: .undecided, mixed: .mixed),
                                      stars: common(\.starRatingState, empty: .unrated, mixed: .mixed),
                                      color: common(\.colorLabelState, empty: .none, mixed: .mixed))
    }

    /// A saved decision recovered in the background shows in a held selection.
    func testRecoveredDecisionReachesAHeldSelection() async throws {
        let (photos, backups, _) = try await proofOrderFixture()
        let gate = PlanningGate()
        let store = gatedProofStore(backups: backups, gate: gate, verified: VerifiedOrder())
        store.openFolder(photos)
        try await wait { if case .ready = store.phase { return true }; return false }
        try await waitAsync { await gate.parked == 1 }
        let held = Set(store.items.indices.filter { ["A.png", "Z.png"].contains(store.items[$0].id) })
        store.setSelection(held)
        XCTAssertEqual(store.effectiveDecisionState, .mixed, "Z.png waits for its content check")
        await gate.release()
        try await wait { store.sessionContentCheck == .finished }
        XCTAssertEqual(store.selectedIndices, held)
        XCTAssertEqual(store.effectiveDecisionState, .yes)
        store.beginTerminationPreparation()
    }

    private func assertSameReview(_ fast: SessionStore, _ reference: SessionStore, _ message: String,
                                  file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(fast.visibleIndices, reference.visibleIndices, message, file: file, line: line)
        XCTAssertEqual(fast.visibleGroups.map(\.id), reference.visibleGroups.map(\.id), message, file: file, line: line)
        XCTAssertEqual(fast.visibleGroups.map(\.indices), reference.visibleGroups.map(\.indices), message,
                       file: file, line: line)
        XCTAssertEqual(fast.visibleGroupTitles, reference.visibleGroupTitles, message, file: file, line: line)
        XCTAssertEqual(fast.gridGroups, reference.gridGroups, message, file: file, line: line)
        XCTAssertEqual(fast.selectedIndices, reference.selectedIndices, message, file: file, line: line)
        XCTAssertEqual(fast.currentIndex, reference.currentIndex, message, file: file, line: line)
        XCTAssertEqual(fast.items.map(\.ratingState), reference.items.map(\.ratingState), message, file: file, line: line)
        XCTAssertEqual(fast.decisionCounterMismatchesForTesting, [], message, file: file, line: line)
        for scope in [CleanUpScope.all, .filtered, .selected] {
            fast.cleanUpScope = scope
            reference.cleanUpScope = scope
            for mode in [CleanUpMode.selection, .trashNo, .keepOnlyYes, .pairedJPEGs, .pairedRAWs] {
                XCTAssertEqual(fast.hasCleanUpTargets(for: mode), reference.hasCleanUpTargets(for: mode),
                               "\(message), \(scope), \(mode)", file: file, line: line)
            }
        }
    }

    /// Four capture days, pairs, singles and Mixed pairs in two folders.
    private func membershipFixture(root: URL) -> [PhotoItem] {
        let ratings: [Rating] = [.yes, .no, .undecided]
        func file(_ id: String, _ rating: Rating, day: Int, offset: Int) -> PhotoFile {
            PhotoFile(id: id, url: root.appendingPathComponent(id),
                      captureDate: Date(timeIntervalSince1970: 1_790_000_000 + Double(day * 86_400 + offset * 60)),
                      cameraModel: nil, lensModel: nil, fileSize: 1, rating: rating)
        }
        return (0..<48).map { i in
            let folder = i.isMultiple(of: 2) ? "A" : "B"
            let name = i.isMultiple(of: 3) ? "R\(i)" : "P\(i)"
            let rating = ratings[i % 3]
            let primary = file("\(folder)/\(name).NEF", rating, day: i % 4, offset: i)
            guard !i.isMultiple(of: 5) else { return PhotoItem(primaryFile: primary) }
            return PhotoItem(primaryFile: primary, pairedFile: file("\(folder)/\(name).JPG",
                                                                 i.isMultiple(of: 7) ? ratings[(i + 1) % 3] : rating,
                                                                 day: i % 4, offset: i))
        }
    }

    /// Ten physical families per subfolder pattern; ratings start varied.
    private func countersFixture(root: URL, separate: Bool) -> [PhotoItem] {
        let ratings: [Rating] = [.yes, .no, .undecided]
        func file(_ id: String, _ rating: Rating) -> PhotoFile {
            PhotoFile(id: id, url: root.appendingPathComponent(id), captureDate: nil,
                      cameraModel: nil, lensModel: nil, fileSize: 1, rating: rating,
                      ratedAt: rating == .undecided ? nil : Date(timeIntervalSince1970: 1_000))
        }
        var items: [PhotoItem] = []
        for i in 0..<12 {
            let rating = ratings[i % 3]
            let other = ratings[(i + i / 3) % 3] // Some pairs start Mixed.
            let families: [(String, String?)] = [
                ("A/X\(i).NEF", "B/X\(i).JPG"),       // Cross-folder pair.
                ("A/C/Y\(i).NEF", "A/C/Y\(i).JPG"),   // Same-folder pair.
                ("A/H\(i).NEF", "A/H\(i).HEIC"),      // Paired for review, never a JPEG target.
                ("B/S\(i).JPG", nil),
                ("R\(i).JPG", nil),
            ]
            for (primary, paired) in families {
                if let paired {
                    if separate {
                        items.append(PhotoItem(primaryFile: file(primary, rating)))
                        items.append(PhotoItem(primaryFile: file(paired, other)))
                    } else {
                        items.append(PhotoItem(primaryFile: file(primary, rating), pairedFile: file(paired, other)))
                    }
                } else {
                    items.append(PhotoItem(primaryFile: file(primary, rating)))
                }
            }
        }
        return items
    }

    private func makeStore(_ items: [PhotoItem], root: URL, advances: Bool = false) -> (SessionStore, () -> Void) {
        let name = "DecisionPathEquivalence.\(UUID())"
        let defaults = UserDefaults(suiteName: name)!
        defaults.set(false, forKey: CameraQualityWarningPreferences.Keys.isHighlightClippingEnabled)
        defaults.set(false, forKey: CameraQualityWarningPreferences.Keys.isShadowClippingEnabled)
        defaults.set(advances, forKey: ReviewPreferences.Keys.advancesAfterDecision)
        let store = SessionStore(
            persistence: SessionPersistence(backupDirectory: root.appendingPathComponent("Backups")),
            saveTrailingDelay: 60, saveMaximumDelay: 60, reviewDefaults: defaults)
        store.items = items
        store.rebuildDerivedDataForTesting(sourceFolder: root)
        store.phase = .ready
        store.pauseQualityCueAnalysis()
        return (store, {
            store.beginTerminationPreparation()
            defaults.removePersistentDomain(forName: name)
        })
    }

    private func disposableRoot() throws -> URL {
        let root = URL(fileURLWithPath: "/private/tmp/Louppe-DecisionPath-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    // MARK: - Helpers

    private func wait(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(condition(), file: file, line: line)
    }

    private struct Generator: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return state
        }
        mutating func next(_ bound: Int) -> Int { Int(next() >> 33) % bound }
    }
}

private actor VerifiedOrder {
    private(set) var ids: [String] = []
    private(set) var maximumInFlight = 0
    private var inFlight = 0
    func append(_ id: String) { ids.append(id) }
    func enter(_ id: String) {
        ids.append(id)
        inFlight += 1
        maximumInFlight = max(maximumInFlight, inFlight)
    }
    func leave() { inFlight -= 1 }
}

/// Parks content-proof planners until released; `arm` parks later ones again.
private actor PlanningGate {
    private(set) var parked = 0
    private var isReleased = false
    private var continuations: [CheckedContinuation<Void, Never>] = []
    func wait() async {
        parked += 1
        if isReleased { return }
        await withCheckedContinuation { continuations.append($0) }
    }
    func release() {
        isReleased = true
        continuations.forEach { $0.resume() }
        continuations = []
    }
    func arm() { isReleased = false }
}
