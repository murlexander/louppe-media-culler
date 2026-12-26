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

    // MARK: - Store letter

    func testStoreLetterNeedsFinishedJobsOnThreeDifferentDays() {
        var progress = SupportLetterProgress()
        for _ in 0..<5 { record(&progress, day: 0) }
        record(&progress, day: 1)
        XCTAssertNil(letter(progress, .tip, at: day(1)))
        record(&progress, day: 2)
        XCTAssertEqual(letter(progress, .tip, at: day(2)), .support)
        XCTAssertEqual(progress.finishedJobs, 3)
        XCTAssertEqual(progress.finishedJobDays.count, 3)
        record(&progress, day: 3)
        XCTAssertEqual(progress.finishedJobDays.count, 3, "bounded")
    }

    func testStoreLetterWaitsAWeekAfterARatingRequest() {
        let progress = threeDayProgress()
        let request = day(2)
        XCTAssertNil(letter(progress, .tip, lastRatingRequest: request, at: request.addingTimeInterval(6 * 86_400)))
        XCTAssertEqual(letter(progress, .tip, lastRatingRequest: request, at: request.addingTimeInterval(7 * 86_400)), .support)
        XCTAssertNil(letter(progress, .tip, lastRatingRequest: request, at: request.addingTimeInterval(-86_400)),
                     "a clock set back before the request")
    }

    // MARK: - 1.16 letter

    func testUpdatersTo116GetItsLetterAtOnceAndNewInstallsDont() {
        let fresh = SupportLetterProgress()
        for version in ["1.16", "1.16.0", "1.16.3"] {
            XCTAssertEqual(letter(fresh, .current, version: version, existing: true, lastRatingRequest: day(0), at: day(0)),
                           .release116, version)
            XCTAssertNil(letter(fresh, .current, version: version, at: day(0)), "a new install: \(version)")
        }
        for version in ["", "1", "1.1", "1.160.0", "1.17.0", "2.16.0"] {
            XCTAssertNil(letter(fresh, .current, version: version, existing: true, at: day(0)), version)
        }
    }

    func testOneLetterPerInstall() {
        var progress = threeDayProgress()
        progress.wasShown = true
        XCTAssertNil(letter(progress, .current, at: day(10)))
        XCTAssertNil(letter(progress, .current, version: "1.16.0", existing: true, at: day(10)))
    }

    // MARK: - Direct letter

    #if !APP_STORE
    func testDirectLetterUsesTheRatingThresholds() {
        var progress = SupportLetterProgress()
        record(&progress, day: 0)
        record(&progress, day: 0)
        XCTAssertNil(letter(progress, .direct, at: day(0)))
        record(&progress, day: 0)
        XCTAssertNil(letter(progress, .direct, at: day(0)), "one day only")
        record(&progress, day: 1)
        XCTAssertEqual(letter(progress, .direct, at: day(1)), .support)
    }
    #endif

    func testJobsThatDontCountLeaveProgressAlone() {
        var progress = SupportLetterProgress()
        let destination = URL(fileURLWithPath: "/private/tmp/support-note-destination")
        let stopped = ExportManager.Outcome(mode: .copy, files: 1, failedPhotos: 0, inconsistentPhotos: 0,
            cancelled: true, cancellationReason: .userConfirmed, journalFailure: false, recoveryRequired: false,
            failureMessage: nil, destination: destination, destinations: [destination], xmpSummary: nil)
        progress.record(.export(stopped), date: firstDay, calendar: calendar)
        XCTAssertEqual(progress, SupportLetterProgress())
    }

    // MARK: - Coordinator

    func testInactiveCoordinatorLeavesDefaultsAlone() throws {
        let asks = SupportAsks(defaults: try makeDefaults(), calendar: calendar)
        asks.recordFinishedJob(copy(), date: firstDay)
        XCTAssertEqual(asks.progress, SupportLetterProgress())
        XCTAssertNil(asks.dueLetter)
    }

    func testAJobFinishedNowWaitsForTheNextLaunch() throws {
        let defaults = try makeDefaults()
        let asks = SupportAsks(defaults: defaults, calendar: calendar)
        activate(asks, at: day(0))
        for day in [0.0, 0, 1, 2] { asks.recordFinishedJob(copy(), date: self.day(day)) }
        XCTAssertNil(asks.dueLetter, "never in the launch that finished the job")
        let next = SupportAsks(defaults: defaults, calendar: calendar)
        activate(next, at: day(2))
        XCTAssertEqual(next.dueLetter, .support)
    }

    func testLetterShowsOnceAndClaimsTheLaunch() throws {
        let defaults = try makeDefaults()
        let asks = try dueAsks(defaults: defaults)
        XCTAssertFalse(asks.allows(.usageCountsConsent), "the panel waits while a letter is due")
        XCTAssertTrue(asks.allows(.ratingRequest))
        asks.letterDidAppear()
        XCTAssertNil(asks.dueLetter)
        XCTAssertFalse(asks.allows(.ratingRequest))
        XCTAssertFalse(asks.allows(.usageCountsConsent))
        let relaunched = SupportAsks(defaults: defaults, calendar: calendar)
        activate(relaunched, version: "1.16.0", existing: true, at: day(5))
        XCTAssertNil(relaunched.dueLetter)
        XCTAssertTrue(relaunched.allows(.usageCountsConsent))
    }

    func testRatingRequestBlocksTheLetterForThatLaunch() throws {
        let asks = try dueAsks(defaults: try makeDefaults())
        asks.didShow(.ratingRequest)
        XCTAssertFalse(asks.allows(.supportLetter))
    }

    func testUnansweredConsentRowTakesOnlyTheFirstLaunchThatShowsIt() throws {
        let defaults = try makeDefaults()
        let first = SupportAsks(defaults: defaults, calendar: calendar)
        activate(first, at: day(0))
        first.consentRowDidAppear()
        first.consentRowDidAppear()
        XCTAssertFalse(first.allows(.ratingRequest))
        XCTAssertFalse(first.allows(.supportLetter))
        let next = SupportAsks(defaults: defaults, calendar: calendar)
        activate(next, at: day(1))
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
        XCTAssertFalse(store.supportAsks.progress.wasShown)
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
        while !store.supportAsks.progress.wasShown, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(store.supportLetter, .release116)
        XCTAssertNotNil(window.attachedSheet)
        XCTAssertTrue(store.supportAsks.progress.wasShown)
        store.supportLetter = nil
    }

    // MARK: - Helpers

    private func letter(_ progress: SupportLetterProgress, _ route: SupportRoute, version: String = "1.17.0",
                        existing: Bool = false, lastRatingRequest: Date? = nil, at date: Date) -> SupportLetter? {
        progress.letter(route: route, version: version, isExistingInstall: existing,
                        lastRatingRequest: lastRatingRequest, at: date)
    }

    private func activate(_ asks: SupportAsks, version: String = "1.17.0", existing: Bool = false, at date: Date) {
        asks.activate(version: version, isExistingInstall: existing, lastRatingRequest: nil, at: date)
    }

    /// A launch with the short letter due.
    private func dueAsks(defaults: UserDefaults) throws -> SupportAsks {
        defaults.set(3, forKey: SupportAsks.Keys.finishedJobs)
        defaults.set([day(0), day(1), day(2)], forKey: SupportAsks.Keys.finishedJobDays)
        let asks = SupportAsks(defaults: defaults, calendar: calendar)
        activate(asks, at: day(2))
        XCTAssertEqual(asks.dueLetter, .support)
        return asks
    }

    private func threeDayProgress() -> SupportLetterProgress {
        var progress = SupportLetterProgress()
        for day in [0.0, 1, 2] { record(&progress, day: day) }
        return progress
    }

    private func day(_ offset: Double) -> Date { firstDay.addingTimeInterval(offset * 86_400) }

    private func record(_ progress: inout SupportLetterProgress, day offset: Double) {
        progress.record(copy(), date: day(offset), calendar: calendar)
    }

    private func copy() -> ReviewPromptJob { .export(exportOutcome()) }

    private func exportOutcome() -> ExportManager.Outcome {
        let destination = URL(fileURLWithPath: "/private/tmp/support-note-destination")
        return ExportManager.Outcome(mode: .copy, files: 2, failedPhotos: 0, inconsistentPhotos: 0,
            cancelled: false, cancellationReason: nil, journalFailure: false, recoveryRequired: false,
            failureMessage: nil, destination: destination, destinations: [destination], xmpSummary: nil)
    }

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
