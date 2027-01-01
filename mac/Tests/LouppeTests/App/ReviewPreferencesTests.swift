import AppKit
import XCTest
@testable import Louppe

@MainActor
final class ReviewPreferencesTests: XCTestCase {
    func testAdvancementOffPreservesMultiSelectionAndOneUndoRestoresBatch() {
        let defaults = makeDefaults()
        ReviewPreferences(advancesAfterDecision: false).save(to: defaults)
        let store = readyStore(defaults: defaults)
        store.selectRange(to: 1)
        store.rate(.yes)
        XCTAssertEqual(store.currentIndex, 0)
        XCTAssertEqual(store.selectedIndices, [0, 1])
        XCTAssertEqual(store.items.map(\.rating), [.yes, .yes, .undecided])
        store.undo()
        XCTAssertEqual(store.items.map(\.rating), [.undecided, .undecided, .undecided])
    }

    func testUnmarkedFilterDoesNotSkipTheNextItemInEitherDirection() {
        for ascending in [true, false] {
            let store = readyStore()
            store.sort = PhotoSort(key: .name, ascending: ascending)
            store.filter.excludedDecisionStates = [.yes, .no]
            store.setIndex(ascending ? 0 : 2)
            store.rate(.yes)
            XCTAssertEqual(store.currentIndex, 1)
            XCTAssertEqual(store.visibleIndices.count, 2)
            store.rate(.no)
            XCTAssertEqual(store.currentIndex, ascending ? 2 : 0)
            store.rate(.yes)
            XCTAssertTrue(store.visibleIndices.isEmpty)
            let ratings = store.items.map(\.rating)
            store.rate(.no)
            XCTAssertEqual(store.items.map(\.rating), ratings, "empty review cannot rate hidden media")
        }
    }

    func testAdvancementOffFilterRemovalKeepsNearestItemInDisplayedOrder() {
        let defaults = makeDefaults()
        ReviewPreferences(advancesAfterDecision: false).save(to: defaults)
        let store = readyStore(defaults: defaults)
        store.sort = PhotoSort(key: .name, ascending: false)
        store.filter.excludedDecisionStates = [.yes, .no]
        store.setIndex(2)
        store.rate(.yes)
        XCTAssertEqual(store.currentIndex, 1)
        XCTAssertEqual(store.effectiveSelection, [1])
        store.selectRange(to: 0)
        store.rate(.no)
        XCTAssertTrue(store.visibleIndices.isEmpty)
        XCTAssertTrue(store.selectedIndices.isEmpty)
    }

    func testPointerAndAccessibleTileDecisionsNeverAdvanceAndStarsStayIndependent() {
        let store = readyStore()
        store.toggleRating(at: 0)
        XCTAssertEqual(store.currentIndex, 0)
        XCTAssertEqual(store.items[0].rating, .yes)
        store.rate(.no, at: 0)
        XCTAssertEqual(store.currentIndex, 0)
        store.setStarRating(.five)
        XCTAssertEqual(store.currentIndex, 0)
        XCTAssertEqual(store.items[0].rating, .no)
        XCTAssertEqual(store.items[0].starRatingState, .stars(.five))
    }

    func testPendingSearchIsAppliedBeforeReviewDecision() {
        let store = readyStore()
        store.filter.searchText = "C.JPG"
        store.rate(.yes)
        XCTAssertEqual(store.items.map(\.rating), [.undecided, .undecided, .yes])
        XCTAssertEqual(store.currentIndex, 2)
    }

    private func makeDefaults() -> UserDefaults {
        let suite = "ReviewPreferencesTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock {
            UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        }
        return defaults
    }

    private func readyStore(
        decisions: [Rating] = [.undecided, .undecided, .undecided],
        defaults: UserDefaults? = nil
    ) -> SessionStore {
        let store = SessionStore(reviewDefaults: defaults ?? makeDefaults())
        store.items = decisions.enumerated().map { index, rating in
            let name = "\(UnicodeScalar(65 + index)!).JPG"
            return PhotoItem(primaryFile: PhotoFile(
                id: name,
                url: URL(fileURLWithPath: "/tmp/\(name)"),
                captureDate: nil,
                cameraModel: nil,
                lensModel: nil,
                fileSize: 1,
                rating: rating
            ))
        }
        store.phase = .ready
        store.sort = PhotoSort(key: .name)
        store.rebuildDerivedDataForTesting()
        return store
    }

    private func key(_ character: String, code: UInt16) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, characters: character,
            charactersIgnoringModifiers: character, isARepeat: false, keyCode: code
        )!
    }

    func testStarsUsePendingSearchResultsInsteadOfHiddenCurrentPhoto() async throws {
        try await checkPendingSearch { $0.setStarRating(.four) }
    }

    func testColorUsesPendingSearchResultsInsteadOfHiddenSelection() async throws {
        try await checkPendingSearch(selectAll: true, dimension: .color) { $0.setColorLabel(.red) }
    }

    func testStarsWithPendingZeroMatchSearchLeaveFilesUntouched() async throws {
        try await checkPendingSearch(matches: false) { $0.setStarRating(.four) }
    }

    func testColorWithPendingZeroMatchSearchLeavesSelectionUntouched() async throws {
        try await checkPendingSearch(selectAll: true, matches: false, dimension: .color) { $0.setColorLabel(.red) }
    }

    func testTileStarsUsePendingSearchBeforeResolvingBatchSelection() async throws {
        try await checkPendingSearch(selectAll: true) { store in
            store.setStarRating(.four, at: store.items.firstIndex { $0.id == "B.png" }!)
        }
    }

    func testTileColorUsesPendingSearchBeforeResolvingBatchSelection() async throws {
        try await checkPendingSearch(selectAll: true, dimension: .color) { store in
            store.setColorLabel(.red, at: store.items.firstIndex { $0.id == "B.png" }!)
        }
    }

    func testTileDecisionUsesPendingSearchBeforeResolvingBatchSelection() async throws {
        try await checkPendingSearch(selectAll: true, dimension: .decision) { store in
            store.rate(.yes, at: store.items.firstIndex { $0.id == "B.png" }!)
        }
    }

    func testTileDecisionCycleUsesPendingSearchBeforeResolvingBatchSelection() async throws {
        try await checkPendingSearch(selectAll: true, dimension: .decision) { store in
            store.toggleRating(at: store.items.firstIndex { $0.id == "B.png" }!)
        }
    }

    private enum Dimension { case decision, stars, color }

    private func checkPendingSearch(
        selectAll: Bool = false, matches: Bool = true, dimension: Dimension = .stars,
        edit: (SessionStore) -> Void
    ) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Louppe-MetadataTiming-\(UUID())")
        let media = root.appendingPathComponent("Media")
        try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let bytes = try XCTUnwrap(Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
        for name in ["A.png", "B.png"] { try bytes.write(to: media.appendingPathComponent(name)) }
        let suite = "SessionMetadataFilterTiming.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.set(false, forKey: CameraQualityWarningPreferences.Keys.isHighlightClippingEnabled)
        defaults.set(false, forKey: CameraQualityWarningPreferences.Keys.isShadowClippingEnabled)
        let store = SessionStore(
            persistence: SessionPersistence(backupDirectory: root.appendingPathComponent("Backups")),
            saveTrailingDelay: 60, saveMaximumDelay: 60,
            operationJournalDirectory: root.appendingPathComponent("Operations"), reviewDefaults: defaults)
        defer {
            store.beginTerminationPreparation()
            defaults.removePersistentDomain(forName: suite)
        }
        store.openFolder(media)
        let deadline = ContinuousClock.now + .seconds(15)
        while store.isSessionTransitioning || store.items.count != 2, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        guard case .ready = store.phase else { return XCTFail("Opening failed: \(store.scanError ?? "timeout")") }
        let a = try XCTUnwrap(store.items.firstIndex { $0.id == "A.png" })
        let b = try XCTUnwrap(store.items.firstIndex { $0.id == "B.png" })
        store.setIndex(a)
        if selectAll { store.selectAllVisible() }
        store.filter.searchText = matches ? "B.png" : "absent"
        // Stay in the same actor turn: the search debounce has not fired.
        edit(store)
        XCTAssertEqual(store.visibleIndices, matches ? [b] : [], "The edit must first commit the search currently on screen")
        XCTAssertEqual(store.items[a].starRatingState, .unrated, "Hidden files must stay untouched")
        XCTAssertEqual(store.items[a].colorLabelState, .none, "Hidden files must stay untouched")
        XCTAssertEqual(store.items[a].ratingState, .undecided, "Hidden files must stay untouched")
        if !matches {
            XCTAssertEqual(store.items[b].colorLabelState, .none)
            XCTAssertEqual(store.items[b].starRatingState, .unrated)
            XCTAssertFalse(store.canUndo, "A search with no matches must not create a metadata edit")
        } else {
            switch dimension {
            case .decision: XCTAssertEqual(store.items[b].ratingState, .yes)
            case .stars: XCTAssertEqual(store.items[b].starRatingState, .stars(.four))
            case .color: XCTAssertEqual(store.items[b].colorLabelState, .label(.red))
            }
        }
        assertCleanUpAvailabilityMatchesFresh(store)
        store.undo()
        XCTAssertTrue(store.items.allSatisfy {
            $0.ratingState == .undecided && $0.starRatingState == .unrated && $0.colorLabelState == .none
        })
        assertCleanUpAvailabilityMatchesFresh(store)
        _ = await store.saveSessionForTermination()
        let idle = await store.waitForPersistenceIdleForTesting()
        XCTAssertTrue(idle)
        for name in ["A.png", "B.png"] {
            XCTAssertEqual(try Data(contentsOf: media.appendingPathComponent(name)), bytes)
        }
    }
}
