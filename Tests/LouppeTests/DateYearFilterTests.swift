#if LOUPPE_TEST_SEAMS
import AppKit
import SwiftUI
import XCTest
@testable import Louppe

@MainActor
final class DateYearFilterTests: XCTestCase {
    func testYearModeHidesUncheckedYearsAndUnknownDates() throws {
        let store = store(try fixture())
        edit(store) {
            $0.dateMode = .specificYears
            $0.excludedYears = [y(2022)]
        }
        XCTAssertTrue(store.filter.dateEnabled)
        XCTAssertEqual(visibleIDs(store), ["A", "B", "UNKNOWN"])

        edit(store) { $0.excludesUnknownYear = true }
        XCTAssertEqual(visibleIDs(store), ["A", "B"])

        // Day exclusions belong to Date mode and cannot narrow Year mode.
        edit(store) { $0.excludedDates = Set(store.availableCaptureDates) }
        XCTAssertEqual(visibleIDs(store), ["A", "B"])
    }

    func testStructuralSyncDropsVanishedYearsAndResetClearsYears() throws {
        let items = try fixture()
        let store = store(items)
        edit(store) {
            $0.dateMode = .specificYears
            $0.excludedYears = [y(2022), y(2024)]
            $0.excludesUnknownYear = true
        }
        XCTAssertEqual(visibleIDs(store), [])
        try trash("C", from: store)
        XCTAssertEqual(store.availableCaptureYears, [y(2024)])
        XCTAssertEqual(store.filter.excludedYears, [y(2024)], "The vanished 2022 exclusion is dropped")
        XCTAssertTrue(store.filter.dateEnabled)

        store.resetFilter()
        XCTAssertEqual(store.filter.dateMode, .range)
        XCTAssertEqual(store.filter.excludedYears, [])
        XCTAssertFalse(store.filter.excludesUnknownYear)
        XCTAssertFalse(store.filterCanReset)
        XCTAssertEqual(visibleIDs(store), ["A", "B", "UNKNOWN"])
    }

    func testRangeModeRefreshStillClampsNarrowedAndExpandsUntouchedBounds() throws {
        let narrowed = store(try fixture())
        let a = try XCTUnwrap(narrowed.items.first { $0.id == "A" }?.captureDay)
        edit(narrowed) { $0.dateFrom = a }
        try trash("B", from: narrowed)
        XCTAssertEqual(narrowed.filter.dateFrom, a)
        XCTAssertEqual(narrowed.filter.dateTo, narrowed.captureDateRange?.upperBound)
        XCTAssertTrue(narrowed.filter.dateEnabled)
        XCTAssertEqual(visibleIDs(narrowed), ["A"])

        for mode in [DateFilterMode.range, .specificYears] {
            let untouched = store(try fixture())
            edit(untouched) { $0.dateMode = mode }
            try trash("C", from: untouched)
            let refreshed = try XCTUnwrap(untouched.captureDateRange)
            XCTAssertEqual(untouched.filter.dateFrom, refreshed.lowerBound, "\(mode)")
            XCTAssertEqual(untouched.filter.dateTo, refreshed.upperBound, "\(mode)")
            XCTAssertFalse(untouched.filter.dateRangeIsNarrowed, "\(mode)")
            XCTAssertFalse(untouched.filter.dateEnabled, "\(mode)")
        }
    }

    // MARK: - Popover layout

    // MARK: - Helpers

    private func fixture() throws -> [PhotoItem] {
        let calendar = Calendar.current
        func date(_ year: Int, _ month: Int, _ day: Int) throws -> Date {
            try XCTUnwrap(calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12)))
        }
        func item(_ id: String, _ date: Date?) -> PhotoItem {
            PhotoItem(id: id, primaryURL: URL(fileURLWithPath: "/tmp/date-year-\(id).JPG"),
                      pairedURL: nil, captureDate: date, cameraModel: nil,
                      lensModel: nil, fileSize: 1)
        }
        return [
            item("A", try date(2024, 3, 1)),
            item("B", try date(2024, 9, 14)),
            item("C", try date(2022, 6, 30)),
            item("UNKNOWN", nil),
        ]
    }

    private func store(_ items: [PhotoItem]) -> SessionStore {
        let store = SessionStore()
        store.items = items
        store.phase = .ready
        store.rebuildDerivedDataForTesting()
        store.resetFilter()
        return store
    }

    /// Mirrors FilterDateSection: one assignment with recomputed date flags.
    private func edit(_ store: SessionStore, _ change: (inout PhotoFilter) -> Void) {
        var filter = store.filter
        change(&filter)
        store.normalizeDateFilter(&filter)
        store.filter = filter
    }

    /// A completed Clean Up: the structural refresh that resynchronizes filters.
    private func trash(_ id: String, from store: SessionStore) throws {
        let index = try XCTUnwrap(store.items.firstIndex { $0.id == id })
        let url = store.items[index].primaryURL
        store.finishCleanUpForTesting(
            TrashBatchResult(
                succeeded: [TrashedPhotoSnapshot(
                    index: index, item: store.items[index],
                    files: [TrashedFile(original: url, trash: url, identity: nil)]
                )],
                stalePhotos: [], failedPhotos: 0, inconsistentPhotos: 0,
                journalFailure: false, requiresRecovery: false
            ),
            mode: .selection,
            preparedSurvivors: []
        )
    }

    /// The fixture's year in the Mac's calendar, matching `PhotoFile`.
    private func y(_ year: Int) -> CaptureYear {
        let calendar = Calendar.current
        return CaptureYear(calendar.date(from: DateComponents(year: year, month: 6, day: 15, hour: 12))!,
                           calendar: calendar)
    }

    private func calendar(_ identifier: Calendar.Identifier) -> Calendar {
        var calendar = Calendar(identifier: identifier)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private func visibleIDs(_ store: SessionStore) -> [String] {
        store.visibleIndices.map { store.items[$0].id }.sorted()
    }

    private func descendants(_ view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap(descendants)
    }
}
#endif
