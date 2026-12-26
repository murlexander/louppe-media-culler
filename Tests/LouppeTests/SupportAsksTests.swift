import SwiftUI
import XCTest
@testable import Louppe

@MainActor
final class SupportAsksTests: XCTestCase {
    private let firstDay = Date(timeIntervalSince1970: 1_800_000_000)
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }
    private var suites: [String] = []

    override func tearDown() {
        for suite in suites { UserDefaults().removePersistentDomain(forName: suite) }
        suites = []
        super.tearDown()
    }

    // MARK: - One ask per launch

    func testNoTwoAsksInOneLaunch() {
        let asks: [UserAsk] = [.usageCountsConsent, .ratingRequest, .supportLetter]
        for first in asks {
            var session = UserAskSession()
            XCTAssertTrue(asks.allSatisfy(session.allows))
            session.show(first)
            for other in asks {
                XCTAssertEqual(session.allows(other), other == first, "\(first) then \(other)")
            }
            for other in asks where other != first { session.show(other) }
            XCTAssertEqual(session.shown, first, "a later ask never replaces the first")
        }
    }

    // MARK: - When a letter is due

    func testFirstLetterNeedsFiveSortingDaysAndTwoWeeks() {
        var history = SupportLetterHistory()
        for day in [0.0, 0, 6, 13, 20] { sort(&history, day) }
        XCTAssertNil(letter(history, day: 26), "four different days")
        sort(&history, 27)
        XCTAssertEqual(letter(history, day: 27), .support)

        var eager = SupportLetterHistory()
        for day in 0..<5 { sort(&eager, Double(day)) }
        XCTAssertNil(letter(eager, day: 13.9), "a busy first week")
        XCTAssertEqual(letter(eager, day: 14), .support)

        var tried = SupportLetterHistory()
        for day in [0.0, 1] { sort(&tried, day) }
        XCTAssertNil(letter(tried, day: 400), "tried it for two days")
    }

    /// Alex, 26 December 2026: a bit more often than every 60 days for people
    /// who sort every week.
    func testAWeeklySorterSeesALetterAboutEverySixWeeks() {
        XCTAssertEqual(letterDays(sortingOn: stride(from: 0, through: 200, by: 7).map { $0 }), [35, 77, 119, 161])
        let trips = [0, 1, 2, 55, 56, 57, 120, 121, 122, 175, 176, 177]
        XCTAssertEqual(letterDays(sortingOn: trips), [57, 176], "fewer for someone who sorts after trips")
    }

    func testStoreLetterWaitsAWeekAfterARatingRequest() {
        let history = dueHistory()
        XCTAssertNil(letter(history, lastRatingRequest: day(30), day: 36))
        XCTAssertEqual(letter(history, lastRatingRequest: day(30), day: 37), .support)
        XCTAssertNil(letter(history, lastRatingRequest: day(30), day: 29), "a clock set back before the request")
    }

    func testUpdatersTo116GetItsLetterFirstAndLaterOnesAfterThat() {
        for version in ["1.16", "1.16.0", "1.16.3"] {
            XCTAssertEqual(letter(SupportLetterHistory(), version: version, existing: true, lastRatingRequest: day(0), day: 0),
                           .release116, version)
            XCTAssertNil(letter(SupportLetterHistory(), version: version, day: 0), "a new install: \(version)")
        }
        for version in ["", "1", "1.1", "1.160.0", "1.17.0", "2.16.0"] {
            XCTAssertNil(letter(SupportLetterHistory(), version: version, existing: true, day: 0), version)
        }
        var history = SupportLetterHistory()
        history.recordLetter(at: day(0))
        for day in 1...5 { sort(&history, Double(day)) }
        XCTAssertNil(letter(history, version: "1.16.1", existing: true, day: 41))
        XCTAssertEqual(letter(history, version: "1.16.1", existing: true, day: 42), .again)
    }

    func testATipOrDontAskAgainEndsItAndTheSupportPagePausesItForAYear() {
        var over = dueHistory()
        over.isOver = true
        XCTAssertNil(letter(over, day: 4_000))
        XCTAssertNil(letter(over, version: "1.16.0", existing: true, day: 4_000))
        var opened = dueHistory()
        opened.lastSupportPage = day(28)
        XCTAssertNil(letter(opened, day: 28 + 364))
        XCTAssertEqual(letter(opened, day: 28 + 365), .support)
    }

    // MARK: - Coordinator

    func testInactiveCoordinatorLeavesDefaultsAlone() throws {
        let defaults = try makeDefaults()
        let asks = SupportAsks(defaults: defaults, calendar: calendar)
        asks.recordSorting()
        XCTAssertEqual(asks.history, SupportLetterHistory())
        XCTAssertNil(defaults.data(forKey: SupportAsks.Keys.history))
    }

    func testSortingCountsEachDayOnceAndALetterWaitsForTheNextLaunch() throws {
        let defaults = try makeDefaults()
        @MainActor final class Clock { var day = 0.0 }
        let clock = Clock()
        let asks = SupportAsks(defaults: defaults, calendar: calendar, now: { self.day(clock.day) })
        activate(asks)
        for day in [0.0, 0, 0.1, 7, 14, 21, 28] { clock.day = day; asks.recordSorting() }
        XCTAssertEqual(asks.history.sortingDays.count, 5)
        XCTAssertNil(asks.dueLetter, "never in the launch that made it due")
        let next = SupportAsks(defaults: defaults, calendar: calendar, now: { self.day(29) })
        activate(next)
        XCTAssertEqual(next.dueLetter, .support)
        next.letterDidAppear()
        XCTAssertEqual(next.history.sortingDays, [])
        XCTAssertFalse(next.allows(.ratingRequest), "one ask per launch")
        XCTAssertFalse(next.allows(.usageCountsConsent))
        let after = SupportAsks(defaults: defaults, calendar: calendar, now: { self.day(29) })
        activate(after)
        XCTAssertNil(after.dueLetter)
        XCTAssertTrue(after.allows(.usageCountsConsent))
    }

    func testAnswersSurviveRelaunch() throws {
        for answer in [{ (asks: SupportAsks) in asks.endLetters() }, { $0.didOpenSupportPage() }] {
            let defaults = try makeDefaults()
            let asks = try dueAsks(defaults: defaults)
            XCTAssertFalse(asks.allows(.usageCountsConsent), "the panel waits while a letter is due")
            answer(asks)
            XCTAssertNil(asks.dueLetter)
            let next = SupportAsks(defaults: defaults, calendar: calendar, now: { self.day(200) })
            activate(next)
            XCTAssertNil(next.dueLetter)
        }
    }

    func testRatingRequestBlocksTheLetterForThatLaunch() throws {
        let asks = try dueAsks(defaults: try makeDefaults())
        asks.didShow(.ratingRequest)
        XCTAssertFalse(asks.allows(.supportLetter))
    }

    func testUnansweredConsentRowTakesOnlyTheFirstLaunchThatShowsIt() throws {
        let defaults = try makeDefaults()
        let first = SupportAsks(defaults: defaults, calendar: calendar)
        activate(first)
        first.consentRowDidAppear()
        first.consentRowDidAppear()
        XCTAssertFalse(first.allows(.ratingRequest))
        XCTAssertFalse(first.allows(.supportLetter))
        let next = SupportAsks(defaults: defaults, calendar: calendar)
        activate(next)
        next.consentRowDidAppear()
        XCTAssertTrue(next.allows(.ratingRequest))
        XCTAssertTrue(next.allows(.supportLetter))
    }

    // MARK: - Where it may open

    func testOnlyAQuietWelcomeMayShowTheLetter() throws {
        let store = SessionStore(reviewDefaults: try makeDefaults(), usageCountsSender: nil)
        XCTAssertTrue(store.isWelcomeQuiet)
        store.scanError = "Couldn’t open the folder"
        XCTAssertFalse(store.isWelcomeQuiet, "a problem on Welcome")
        store.scanError = nil
        store.presentCountReportForTesting(try XCTUnwrap(CountReportNotice(xmp: xmpResult())))
        XCTAssertFalse(store.isWelcomeQuiet, "a job's result")
        store.dismissStatusNotice()
        XCTAssertTrue(store.isWelcomeQuiet)
        store.phase = .ready
        XCTAssertFalse(store.isWelcomeQuiet, "a folder is open")
    }

    func testOpeningAnythingLeavesTheLetterForALaterLaunch() throws {
        let defaults = try makeDefaults()
        let store = SessionStore(reviewDefaults: defaults, usageCountsSender: nil)
        store.supportAsks.activate(version: "1.16.0", isExistingInstall: true, lastRatingRequest: nil)
        XCTAssertEqual(store.supportAsks.dueLetter, .release116)
        _ = store.beginExternalFolderRequest()
        XCTAssertNil(store.supportAsks.dueLetter)
        XCTAssertTrue(store.supportAsks.allows(.usageCountsConsent), "the panel no longer waits")
        XCTAssertNil(store.supportAsks.history.lastLetter)
        let next = SessionStore(reviewDefaults: defaults, usageCountsSender: nil)
        next.supportAsks.activate(version: "1.16.0", isExistingInstall: true, lastRatingRequest: nil)
        XCTAssertEqual(next.supportAsks.dueLetter, .release116)
    }

    /// The letter must never cost someone the folder they opened from Finder.
    func testAFinderOpenClosesTheLetterAndOpensTheFolder() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("letter-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = SessionStore(reviewDefaults: try makeDefaults(), usageCountsSender: nil)
        let opening = FolderOpening()
        opening.store = store
        store.supportLetter = .release116
        XCTAssertNil(opening.open([folder]))
        XCTAssertNil(store.supportLetter)
        let deadline = ContinuousClock.now + .seconds(10)
        while store.sourceFolder == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(store.sourceFolder?.standardizedFileURL.path, folder.standardizedFileURL.path)
        XCTAssertNil(opening.error)
        store.cancelScan()
    }

    func testTheRealWindowOpensTheLetterOnWelcomeAndUsesItUp() async throws {
        let defaults = try makeDefaults()
        let store = SessionStore(reviewDefaults: defaults, usageCountsSender: nil)
        store.supportAsks.activate(version: "1.16.0", isExistingInstall: true, lastRatingRequest: nil)
        let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 760, height: 600),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: RootView(store: store))
        window.orderBack(nil)
        defer { window.close() }
        let deadline = ContinuousClock.now + .seconds(10)
        while store.supportAsks.history.lastLetter == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(store.supportLetter, .release116)
        XCTAssertNotNil(window.attachedSheet)
        XCTAssertNotNil(store.supportAsks.history.lastLetter)
        store.supportLetter = nil
    }

    // MARK: - Helpers

    private func letter(_ history: SupportLetterHistory, version: String = "1.17.0", existing: Bool = false,
                        lastRatingRequest: Date? = nil, day offset: Double) -> SupportLetter? {
        history.letter(version: version, isExistingInstall: existing, lastRatingRequest: lastRatingRequest, at: day(offset))
    }

    private func sort(_ history: inout SupportLetterHistory, _ offset: Double) {
        _ = history.recordSorting(at: day(offset), calendar: calendar)
    }

    /// The days a letter opens for someone who launches Louppe only to sort.
    private func letterDays(sortingOn days: [Int]) -> [Int] {
        var history = SupportLetterHistory()
        var shown: [Int] = []
        for day in days {
            if letter(history, day: Double(day)) != nil {
                shown.append(day)
                history.recordLetter(at: self.day(Double(day)))
            }
            sort(&history, Double(day))
        }
        return shown
    }

    private func dueHistory() -> SupportLetterHistory {
        var history = SupportLetterHistory()
        for day in [0.0, 7, 14, 21, 28] { sort(&history, day) }
        return history
    }

    private func activate(_ asks: SupportAsks) {
        asks.activate(version: "1.17.0", isExistingInstall: false, lastRatingRequest: nil)
    }

    /// A launch with the first letter due.
    private func dueAsks(defaults: UserDefaults) throws -> SupportAsks {
        defaults.set(try JSONEncoder().encode(dueHistory()), forKey: SupportAsks.Keys.history)
        let asks = SupportAsks(defaults: defaults, calendar: calendar, now: { self.day(30) })
        activate(asks)
        XCTAssertEqual(asks.dueLetter, .support)
        return asks
    }

    private func day(_ offset: Double) -> Date { firstDay.addingTimeInterval(offset * 86_400) }

    private func xmpResult() -> XMPPublicationResult {
        XMPPublicationResult(created: 1, updated: 0, alreadyCurrent: 0, skipped: 0,
                             conflicts: 0, failed: 0, cancelled: false, details: [])
    }

    private func makeDefaults() throws -> UserDefaults {
        let suite = "SupportAsksTests.\(UUID().uuidString)"
        suites.append(suite)
        return try XCTUnwrap(UserDefaults(suiteName: suite))
    }
}
