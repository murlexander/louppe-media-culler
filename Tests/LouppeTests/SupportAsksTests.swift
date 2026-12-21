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
        let asks: [UserAsk] = [.usageCountsConsent, .ratingRequest, .supportNote]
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

    // MARK: - Store tip note

    func testTipNeedsFinishedJobsOnThreeDifferentDays() {
        var progress = SupportNoteProgress()
        for _ in 0..<5 { record(&progress, day: 0) }
        record(&progress, day: 1)
        XCTAssertFalse(progress.isEligible(.tip, lastRatingRequest: nil, at: day(1)))
        record(&progress, day: 2)
        XCTAssertTrue(progress.isEligible(.tip, lastRatingRequest: nil, at: day(2)))
        XCTAssertEqual(progress.finishedJobs, 3)
        XCTAssertEqual(progress.finishedJobDays.count, 3)
        record(&progress, day: 3)
        XCTAssertEqual(progress.finishedJobDays.count, 3, "bounded")
    }

    func testTipWaitsAWeekAfterARatingRequest() {
        let progress = threeDayProgress()
        let request = day(2)
        XCTAssertFalse(progress.isEligible(.tip, lastRatingRequest: request, at: request.addingTimeInterval(6 * 86_400)))
        XCTAssertTrue(progress.isEligible(.tip, lastRatingRequest: request, at: request.addingTimeInterval(7 * 86_400)))
        XCTAssertFalse(progress.isEligible(.tip, lastRatingRequest: request, at: request.addingTimeInterval(-86_400)),
                       "a clock set back before the request")
    }

    func testNoteShowsOnceEver() {
        var progress = threeDayProgress()
        progress.wasShown = true
        XCTAssertFalse(progress.isEligible(.tip, lastRatingRequest: nil, at: day(10)))
        #if !APP_STORE
        XCTAssertFalse(progress.isEligible(.starOrTip, lastRatingRequest: nil, at: day(10)))
        #endif
    }

    // MARK: - Direct support note

    #if !APP_STORE

    func testDirectNoteUsesTheRatingThresholds() {
        var progress = SupportNoteProgress()
        record(&progress, day: 0)
        record(&progress, day: 0)
        XCTAssertFalse(progress.isEligible(.starOrTip, lastRatingRequest: nil, at: day(0)))
        record(&progress, day: 0)
        XCTAssertFalse(progress.isEligible(.starOrTip, lastRatingRequest: nil, at: day(0)), "one day only")
        record(&progress, day: 1)
        XCTAssertTrue(progress.isEligible(.starOrTip, lastRatingRequest: nil, at: day(1)))
    }
    #endif

    func testJobsThatDontCountLeaveProgressAlone() {
        var progress = SupportNoteProgress()
        let destination = URL(fileURLWithPath: "/private/tmp/support-note-destination")
        let stopped = ExportManager.Outcome(mode: .copy, files: 1, failedPhotos: 0, inconsistentPhotos: 0,
            cancelled: true, cancellationReason: .userConfirmed, journalFailure: false, recoveryRequired: false,
            failureMessage: nil, destination: destination, destinations: [destination], xmpSummary: nil)
        progress.record(.export(stopped), date: firstDay, calendar: calendar)
        XCTAssertEqual(progress, SupportNoteProgress())
    }

    // MARK: - Coordinator

    func testInactiveCoordinatorLeavesDefaultsAlone() throws {
        let defaults = try makeDefaults()
        let asks = SupportAsks(defaults: defaults, calendar: calendar)
        asks.recordFinishedJob(copy(), date: firstDay)
        XCTAssertEqual(asks.progress, SupportNoteProgress())
        XCTAssertNil(asks.note(.current, ratingRequestPending: false, lastRatingRequest: nil, at: firstDay))
    }

    func testNoteIsOfferedOnceAndClaimsTheLaunch() throws {
        let defaults = try makeDefaults()
        let asks = eligibleAsks(defaults: defaults)
        XCTAssertNil(asks.note(.current, ratingRequestPending: true, lastRatingRequest: nil, at: day(2)),
                     "a waiting rating request goes first")
        XCTAssertEqual(asks.note(.current, ratingRequestPending: false, lastRatingRequest: nil, at: day(2)), .current)
        asks.noteDidAppear()
        XCTAssertFalse(asks.allows(.ratingRequest))
        XCTAssertFalse(asks.allows(.usageCountsConsent))
        XCTAssertNil(asks.note(.current, ratingRequestPending: false, lastRatingRequest: nil, at: day(2)))
        // Next launch: the note is used up for good.
        let relaunched = SupportAsks(defaults: defaults, calendar: calendar)
        relaunched.activate()
        XCTAssertTrue(relaunched.progress.wasShown)
        XCTAssertNil(relaunched.note(.current, ratingRequestPending: false, lastRatingRequest: nil, at: day(5)))
    }

    func testConsentRowOrRatingRequestBlocksTheNoteForThatLaunch() throws {
        for earlier in [UserAsk.usageCountsConsent, .ratingRequest] {
            let asks = eligibleAsks(defaults: try makeDefaults())
            asks.didShow(earlier)
            XCTAssertNil(asks.note(.current, ratingRequestPending: false, lastRatingRequest: nil, at: day(30)), "\(earlier)")
        }
    }

    func testUnansweredConsentRowTakesOnlyTheFirstLaunchThatShowsIt() throws {
        let defaults = try makeDefaults()
        let first = eligibleAsks(defaults: defaults)
        first.consentRowDidAppear()
        first.consentRowDidAppear()
        XCTAssertFalse(first.allows(.ratingRequest))
        let next = SupportAsks(defaults: defaults, calendar: calendar)
        next.activate()
        next.consentRowDidAppear()
        XCTAssertTrue(next.allows(.ratingRequest))
        XCTAssertEqual(next.note(.current, ratingRequestPending: false, lastRatingRequest: nil, at: day(2)), .current)
    }

    // MARK: - Result panel

    func testCleanFinishedJobPanelCarriesTheNoteAndOthersDont() throws {
        let defaults = try makeDefaults()
        // Progress from earlier days; this job makes the note due.
        let yesterday = Calendar.current.startOfDay(for: Date.now.addingTimeInterval(-86_400))
        let earlier = Calendar.current.startOfDay(for: Date.now.addingTimeInterval(-2 * 86_400))
        defaults.set(2, forKey: SupportAsks.Keys.finishedJobs)
        defaults.set([earlier, yesterday], forKey: SupportAsks.Keys.finishedJobDays)
        let store = SessionStore(reviewDefaults: defaults, usageCountsSender: nil)
        store.supportAsks.activate()

        store.presentCountReportForTesting(try XCTUnwrap(CountReportNotice(xmp: xmpResult())))
        let unrelated = try XCTUnwrap(store.statusNotice)
        XCTAssertNil(store.supportNote(for: unrelated), "a panel without a counted job")

        store.isExportPresented = true
        store.presentExportCompletion(exportOutcome())
        let notice = try XCTUnwrap(store.statusNotice)
        #if APP_STORE
        XCTAssertEqual(store.supportNote(for: notice), .tip)
        #else
        XCTAssertEqual(store.supportNote(for: notice), .starOrTip)
        #endif
        store.supportNoteDidAppear()
        XCTAssertNotNil(store.supportNote(for: notice), "appearing uses it up without hiding it")
        store.dismissStatusNotice()
        XCTAssertNil(store.statusNotice, "the panel's Close takes the note with it")
        XCTAssertNil(store.supportNote(for: notice))

        store.isExportPresented = true
        store.presentExportCompletion(exportOutcome())
        XCTAssertNil(store.supportNote(for: try XCTUnwrap(store.statusNotice)), "once ever")
    }

    // MARK: - Helpers

    private func eligibleAsks(defaults: UserDefaults) -> SupportAsks {
        let asks = SupportAsks(defaults: defaults, calendar: calendar)
        asks.activate()
        for day in [0.0, 0, 1, 2] { asks.recordFinishedJob(copy(), date: self.day(day)) }
        return asks
    }

    private func threeDayProgress() -> SupportNoteProgress {
        var progress = SupportNoteProgress()
        for day in [0.0, 1, 2] { record(&progress, day: day) }
        return progress
    }

    private func day(_ offset: Double) -> Date { firstDay.addingTimeInterval(offset * 86_400) }

    private func record(_ progress: inout SupportNoteProgress, day offset: Double) {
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
