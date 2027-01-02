import Combine
import XCTest
@testable import Louppe

/// Records payloads and answers from a script; can hold one request in
/// flight. No network.
private actor ScriptedSender: UsageCountsSending {
    private(set) var payloads: [UsageCountsPayload] = []
    private var script: [UsageCountsDelivery]
    private var holdsNext = false
    private var held: CheckedContinuation<Void, Never>?

    init(_ script: [UsageCountsDelivery] = []) { self.script = script }

    func send(_ payload: UsageCountsPayload) async -> UsageCountsDelivery {
        payloads.append(payload)
        if holdsNext {
            holdsNext = false
            await withCheckedContinuation { held = $0 }
        }
        return script.isEmpty ? .delivered : script.removeFirst()
    }

    func holdNextRequest() { holdsNext = true }
    var isHolding: Bool { held != nil }
    func release() { held?.resume(); held = nil }
    var events: [UsageCountsEvent] { payloads.map(\.event) }
}

@MainActor
private final class TestClock {
    var now: Date
    init(_ now: Date) { self.now = now }
    func advance(hours: Double) { now = now.addingTimeInterval(hours * 3_600) }
}

@MainActor
final class UsageCountsTests: XCTestCase {
    /// Monday 4 January 2027, 09:00 UTC: ISO week 2027-W01.
    private let start = Date(timeIntervalSince1970: 1_799_053_200)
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

    // MARK: - Milestones

    func testFirstMarkIsTheFirstUserMarkAndHappensOnce() {
        var state = UsageCountsState()
        XCTAssertEqual(state.recordMark(at: start, channel: .direct, calendar: calendar), .firstMark)
        XCTAssertEqual(state.firstMark, .init(date: start, channel: .direct))
        XCTAssertNil(state.recordMark(at: start.addingTimeInterval(60), channel: .direct, calendar: calendar))
        XCTAssertEqual(state.firstMark?.date, start)
    }

    func testSecondDayNeedsTwelveHoursAndALaterCalendarDay() {
        // 09:00 → 23:00 the same day: 14 hours, same day.
        XCTAssertFalse(UsageCountsState.isSecondDay(start.addingTimeInterval(14 * 3_600), after: start, calendar: calendar))
        // 23:00 → 06:00 the next day: a later day, only 7 hours.
        let late = start.addingTimeInterval(14 * 3_600)
        XCTAssertFalse(UsageCountsState.isSecondDay(late.addingTimeInterval(7 * 3_600), after: late, calendar: calendar))
        // 23:00 → 11:00 the next day: both.
        XCTAssertTrue(UsageCountsState.isSecondDay(late.addingTimeInterval(12 * 3_600), after: late, calendar: calendar))
        // Exactly 30 days later still counts; a minute more doesn't.
        XCTAssertTrue(UsageCountsState.isSecondDay(start.addingTimeInterval(30 * 86_400), after: start, calendar: calendar))
        XCTAssertFalse(UsageCountsState.isSecondDay(start.addingTimeInterval(30 * 86_400 + 60), after: start, calendar: calendar))
    }

    func testSecondDayIsRecordedOnceAndNeverAfterThirtyDays() {
        var state = UsageCountsState()
        _ = state.recordMark(at: start, channel: .direct, calendar: calendar)
        XCTAssertNil(state.recordMark(at: start.addingTimeInterval(31 * 86_400), channel: .direct, calendar: calendar))
        XCTAssertNil(state.secondDay)

        var recorded = UsageCountsState()
        _ = recorded.recordMark(at: start, channel: .direct, calendar: calendar)
        let next = start.addingTimeInterval(86_400)
        XCTAssertEqual(recorded.recordMark(at: next, channel: .direct, calendar: calendar), .secondDay)
        XCTAssertNil(recorded.recordMark(at: next.addingTimeInterval(86_400), channel: .direct, calendar: calendar))
        XCTAssertEqual(recorded.secondDay, next)
    }

    func testClockSetBackNeverRecordsASecondDay() {
        var state = UsageCountsState()
        _ = state.recordMark(at: start, channel: .direct, calendar: calendar)
        XCTAssertNil(state.recordMark(at: start.addingTimeInterval(-2 * 86_400), channel: .direct, calendar: calendar))
        XCTAssertNil(state.secondDay)
        // A real later day still counts afterwards.
        XCTAssertEqual(state.recordMark(at: start.addingTimeInterval(86_400), channel: .direct, calendar: calendar), .secondDay)
    }

    // MARK: - Order and consent

    func testNothingIsSentBeforeShareAndEventsGoInOrder() {
        var state = UsageCountsState(isExistingInstall: false)
        _ = state.recordMark(at: start, channel: .direct, calendar: calendar)
        _ = state.recordMark(at: start.addingTimeInterval(86_400), channel: .direct, calendar: calendar)
        XCTAssertNil(state.nextEventToSend(), "unanswered")
        state.choose(.dontShare, at: start, channel: .direct)
        XCTAssertNil(state.nextEventToSend(), "Don't Share")
        state.choose(.share, at: start.addingTimeInterval(40 * 86_400), channel: .direct)
        XCTAssertEqual(state.nextEventToSend(), .optedIn)
        state.sent.insert(.optedIn)
        // A first mark from 40 days ago still goes once sharing is on.
        XCTAssertEqual(state.nextEventToSend(), .firstMark)
        state.sent.insert(.firstMark)
        XCTAssertEqual(state.nextEventToSend(), .secondDay)
        state.sent.insert(.secondDay)
        XCTAssertNil(state.nextEventToSend())
    }

    func testMarksWaitForOptedInAndSecondDayWaitsForFirstMark() {
        var state = UsageCountsState(isExistingInstall: false)
        state.choose(.share, at: start, channel: .direct)
        _ = state.recordMark(at: start, channel: .direct, calendar: calendar)
        _ = state.recordMark(at: start.addingTimeInterval(86_400), channel: .direct, calendar: calendar)
        XCTAssertEqual(state.nextEventToSend(), .optedIn)
        state.sent.insert(.secondDay) // never skips ahead of the order
        XCTAssertEqual(state.nextEventToSend(), .optedIn)
    }

    func testOptInIsRecordedOnceAcrossOffAndOn() {
        var state = UsageCountsState(isExistingInstall: false)
        state.choose(.share, at: start, channel: .direct)
        state.choose(.dontShare, at: start.addingTimeInterval(3_600), channel: .direct)
        state.choose(.share, at: start.addingTimeInterval(30 * 86_400), channel: .store)
        XCTAssertEqual(state.optIn, .init(date: start, channel: .direct))
    }

    func testRefusedEventIsFinishedAndTheNextOneMayGo() {
        var state = UsageCountsState(isExistingInstall: false)
        state.choose(.share, at: start, channel: .direct)
        _ = state.recordMark(at: start, channel: .direct, calendar: calendar)
        state.refused.insert(.optedIn)
        XCTAssertEqual(state.nextEventToSend(), .firstMark)
    }

    func testDeliveryClassification() {
        XCTAssertEqual(UsageCountsDelivery(status: 204), .delivered)
        XCTAssertEqual(UsageCountsDelivery(status: 200), .delivered)
        XCTAssertEqual(UsageCountsDelivery(status: 400), .refused(status: 400))
        XCTAssertEqual(UsageCountsDelivery(status: 405), .refused(status: 405))
        for status in [301, 403, 404, 409, 429, 500, 503] {
            XCTAssertEqual(UsageCountsDelivery(status: status), .retryLater, "\(status)")
        }
    }

    // MARK: - First finished job, camera and Apple Photos

    func testEachFirstIsRecordedOnceAndSentWithItsOwnWeek() async throws {
        let sender = ScriptedSender()
        let (counts, clock) = try make(sender: sender)
        counts.recordFirst(\.firstCamera)
        clock.advance(hours: 8 * 24)
        counts.recordFirst(\.firstCamera)
        counts.recordFirst(\.firstPhotos)
        counts.recordFirst(\.firstFinish)
        await counts.waitForSendingForTesting()
        let before = await sender.payloads
        XCTAssertTrue(before.isEmpty, "nothing before Share")
        // No Yes or No yet: the others don't wait for one.
        counts.choose(.share)
        await counts.waitForSendingForTesting()
        let sent = await sender.payloads
        XCTAssertEqual(sent, [
            .init(event: .optedIn, channel: .direct, cohort: "2027-W02"),
            .init(event: .firstFinish, channel: .direct, cohort: "2027-W02"),
            .init(event: .firstCamera, channel: .direct, cohort: "2027-W01"),
            .init(event: .firstPhotos, channel: .direct, cohort: "2027-W02"),
        ])
        counts.recordFirst(\.firstFinish)
        counts.recordUserMark()
        await counts.waitForSendingForTesting()
        let events = await sender.events
        XCTAssertEqual(events.suffix(from: 4), [.firstMark], "each goes once")
    }

    func testFirstsBeforeLaunchPreparationAreNotRecorded() throws {
        let counts = UsageCounts(defaults: try makeDefaults(), sender: nil)
        counts.recordFirst(\.firstFinish)
        XCTAssertNil(counts.state.firstFinish)
    }

    /// The state a build with three counts saved still opens.
    func testStateSavedBeforeTheNewCountsKeepsItsAnswer() throws {
        let defaults = try makeDefaults()
        defaults.set(Data(#"{"consent":"share","isExistingInstall":true,"optIn":{"date":0,"channel":"store"},"sent":["opted_in"],"refused":[]}"#.utf8),
                     forKey: UsageCounts.stateKey)
        let counts = UsageCounts(defaults: defaults, sender: nil)
        XCTAssertEqual(counts.consent, .share)
        XCTAssertEqual(counts.state.sent, [.optedIn])
        XCTAssertNil(counts.state.firstCamera)
    }

    func testACardIsAVolumeWithADCIMFolder() {
        func holds(_ path: String) -> Bool { UsageCountsCard.holds(URL(fileURLWithPath: path)) }
        XCTAssertTrue(holds("/Volumes/CARD/DCIM/100_FUJI/A.JPG"))
        XCTAssertTrue(holds("/Volumes/card/dcim/A.JPG"))
        XCTAssertFalse(holds("/Volumes/T9/Archive/A.JPG"))
        XCTAssertFalse(holds("/Users/me/Pictures/DCIM/A.JPG"), "a copy on the Mac")
        XCTAssertFalse(holds("/Volumes/A.JPG"))
    }

    func testFinishedCopyCountsAndAFailedOneDoesNot() throws {
        let (store, root) = try readyStore(defaults: try makeDefaults())
        defer { try? FileManager.default.removeItem(at: root) }
        store.usageCounts.prepareForLaunch { false }
        func outcome(failedPhotos: Int) -> ExportManager.Outcome {
            .init(mode: .copy, files: 1, failedPhotos: failedPhotos, inconsistentPhotos: 0, cancelled: false,
                  cancellationReason: nil, journalFailure: false, recoveryRequired: false, failureMessage: nil,
                  destination: root, destinations: [root], xmpSummary: nil)
        }
        store.presentExportCompletion(outcome(failedPhotos: 1))
        XCTAssertNil(store.usageCounts.state.firstFinish)
        store.presentExportCompletion(outcome(failedPhotos: 0))
        XCTAssertNotNil(store.usageCounts.state.firstFinish)
    }

    // MARK: - Payload

    func testPayloadHasOnlyEventChannelAndCohort() throws {
        var state = UsageCountsState(isExistingInstall: false)
        state.choose(.share, at: start.addingTimeInterval(-7 * 86_400), channel: .store)
        _ = state.recordMark(at: start, channel: .direct, calendar: calendar)
        let optedIn = try XCTUnwrap(state.payload(for: .optedIn))
        XCTAssertEqual(optedIn, .init(event: .optedIn, channel: .store, cohort: "2026-W53"))
        let first = try XCTUnwrap(state.payload(for: .firstMark))
        XCTAssertEqual(String(decoding: try first.encoded(), as: UTF8.self),
                       #"{"channel":"direct","cohort":"2027-W01","event":"first_mark"}"#)
        // second_day keeps the first mark's channel and week.
        XCTAssertEqual(state.payload(for: .secondDay), .init(event: .secondDay, channel: .direct, cohort: "2027-W01"))
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: try first.encoded()) as? [String: String])
        XCTAssertEqual(Set(body.keys), ["event", "channel", "cohort"])
    }

    func testExistingInstallsUseTheExistingCohort() {
        var state = UsageCountsState(isExistingInstall: true)
        state.choose(.share, at: start, channel: .direct)
        _ = state.recordMark(at: start, channel: .direct, calendar: calendar)
        XCTAssertEqual(state.payload(for: .optedIn)?.cohort, "existing")
        XCTAssertEqual(state.payload(for: .firstMark)?.cohort, "existing")
        XCTAssertNil(UsageCountsState().payload(for: .optedIn), "no payload before classification")
    }

    func testISOWeekUsesUTCAndTheISOYear() {
        // Thursday 31 December 2026 and Friday 1 January 2027 are both in 2026-W53.
        XCTAssertEqual(UsageCountsCohort.isoWeek(of: Date(timeIntervalSince1970: 1_798_675_200)), "2026-W53")
        XCTAssertEqual(UsageCountsCohort.isoWeek(of: Date(timeIntervalSince1970: 1_798_761_600)), "2026-W53")
        XCTAssertEqual(UsageCountsCohort.isoWeek(of: start), "2027-W01")
        // Sunday 23:59 UTC is still the previous week, wherever the Mac is.
        XCTAssertEqual(UsageCountsCohort.isoWeek(of: start.addingTimeInterval(-9 * 3_600 - 60)), "2026-W53")
    }

    func testRequestIsAPlainJSONPostToTheCountsEndpoint() throws {
        let payload = UsageCountsPayload(event: .optedIn, channel: .direct, cohort: "2027-W01")
        let request = try URLSessionUsageCountsSender.request(for: payload)
        XCTAssertEqual(request.url, URL(string: "https://louppe-counts.alex-markin.com/v1/count"))
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
        XCTAssertEqual(request.value(forHTTPHeaderField: "User-Agent"), "Louppe")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Accept-Language"), "en", "never the Mac's languages")
        XCTAssertFalse(request.httpShouldHandleCookies)
        XCTAssertEqual(request.timeoutInterval, 10)
        XCTAssertEqual(request.httpBody, try payload.encoded())
        XCTAssertLessThanOrEqual(try XCTUnwrap(request.httpBody).count, 256)
    }

    // MARK: - Where sending is allowed

    func testOnlyProductionLaunchesMaySend() {
        func permitted(debug: Bool = false, review: Bool = false, testHost: Bool = false,
                       environment: [String: String] = [:]) -> Bool {
            UsageCountsTransmission.isPermitted(isDebugBuild: debug, isReviewBuild: review,
                                                isTestHost: testHost, environment: environment)
        }
        XCTAssertTrue(permitted())
        XCTAssertFalse(permitted(debug: true))
        XCTAssertFalse(permitted(review: true))
        XCTAssertFalse(permitted(testHost: true))
        XCTAssertFalse(permitted(environment: ["LOUPPE_BACKGROUND_LAUNCH": "1"]), "install_local launch check")
        XCTAssertFalse(permitted(environment: ["LOUPPE_CAPTURE_OUTPUT": "/private/tmp/x"]), "capture run")
        XCTAssertFalse(permitted(environment: ["XCTestConfigurationFilePath": "/x"]))
        XCTAssertTrue(permitted(environment: ["LOUPPE_BACKGROUND_LAUNCH": "0"]))
        // This test process is a debug test host.
        XCTAssertFalse(UsageCountsTransmission.isPermittedInThisProcess)
        XCTAssertNil(UsageCountsTransmission.liveSender())
    }

    // MARK: - Existing installs

    func testEachSignalMarksAnExistingInstall() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Louppe-UsageSignals-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let photos = root.appendingPathComponent("PhotosReview")
        let sessions = root.appendingPathComponent("Sessions")
        func existing(_ defaults: UserDefaults) -> Bool {
            UsageCountsInstallSignals.isExistingInstall(defaults: defaults, photosReviewDirectory: photos,
                                                        sessionBackupDirectory: sessions)
        }
        XCTAssertFalse(existing(try makeDefaults()), "a fresh install")

        let recents = try makeDefaults()
        recents.set(try JSONSerialization.data(withJSONObject: [["path": "/Volumes/CARD"]]), forKey: "recentFolderBookmarks")
        XCTAssertTrue(existing(recents), "recent folder bookmarks")
        let legacy = try makeDefaults()
        legacy.set(["/Volumes/CARD"], forKey: "recentFolders")
        XCTAssertTrue(existing(legacy), "legacy recent paths")
        let quickStart = try makeDefaults()
        quickStart.set(false, forKey: "louppe.showQuickStart")
        XCTAssertTrue(existing(quickStart), "quick-start preference")
        let review = try makeDefaults()
        review.set("1.14.0", forKey: "louppe.appStoreReview.lastRequestedVersion")
        XCTAssertTrue(existing(review), "rating request progress")

        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        XCTAssertFalse(existing(try makeDefaults()), "an empty backups folder")
        try Data("{}".utf8).write(to: sessions.appendingPathComponent("backup.json"))
        XCTAssertTrue(existing(try makeDefaults()), "session backups")
        try FileManager.default.removeItem(at: sessions)
        try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
        XCTAssertTrue(existing(try makeDefaults()), "Photos review decisions")
    }

    func testClassificationIsDecidedOnceAtTheFirstLaunch() throws {
        let defaults = try makeDefaults()
        var asked = 0
        let first = UsageCounts(defaults: defaults, sender: nil)
        first.prepareForLaunch { asked += 1; return false }
        first.prepareForLaunch { asked += 1; return true }
        XCTAssertEqual(asked, 1)
        // A later launch, after folders were opened, keeps the answer.
        let later = UsageCounts(defaults: defaults, sender: nil)
        later.prepareForLaunch { asked += 1; return true }
        XCTAssertEqual(asked, 1)
        XCTAssertEqual(later.state.isExistingInstall, false)
    }

    // MARK: - Sending

    func testUnansweredRecordsMilestonesAndSendsNothing() async throws {
        let sender = ScriptedSender()
        let (counts, _) = try make(sender: sender)
        counts.recordUserMark()
        await counts.waitForSendingForTesting()
        XCTAssertTrue(counts.needsConsentChoice)
        XCTAssertNotNil(counts.state.firstMark)
        let sent = await sender.payloads
        XCTAssertTrue(sent.isEmpty)
    }

    func testMarksBeforeLaunchPreparationAreNotRecorded() throws {
        let counts = UsageCounts(defaults: try makeDefaults(), sender: nil)
        counts.recordUserMark()
        XCTAssertNil(counts.state.firstMark)
        XCTAssertFalse(counts.needsConsentChoice)
    }

    func testShareSendsOptedInThenPendingMarksOnce() async throws {
        let sender = ScriptedSender()
        let (counts, clock) = try make(sender: sender)
        counts.recordUserMark()
        counts.choose(.share)
        await counts.waitForSendingForTesting()
        var events = await sender.events
        XCTAssertEqual(events, [.optedIn, .firstMark])
        clock.advance(hours: 25)
        counts.recordUserMark()
        await counts.waitForSendingForTesting()
        clock.advance(hours: 25)
        counts.recordUserMark()
        await counts.waitForSendingForTesting()
        events = await sender.events
        XCTAssertEqual(events, [.optedIn, .firstMark, .secondDay])
        XCTAssertEqual(counts.state.sent, [.optedIn, .firstMark, .secondDay])
        let payloads = await sender.payloads
        XCTAssertEqual(payloads.map(\.channel), [.direct, .direct, .direct])
    }

    func testDontShareSendsNothingAndLaterShareSendsWhatHappened() async throws {
        let sender = ScriptedSender()
        let (counts, clock) = try make(sender: sender)
        counts.choose(.dontShare)
        counts.recordUserMark()
        clock.advance(hours: 24)
        counts.recordUserMark()
        await counts.waitForSendingForTesting()
        var events = await sender.events
        XCTAssertTrue(events.isEmpty)
        XCTAssertFalse(counts.needsConsentChoice)
        // Settings switch on 40 days later.
        clock.advance(hours: 40 * 24)
        counts.choose(.share)
        await counts.waitForSendingForTesting()
        events = await sender.events
        XCTAssertEqual(events, [.optedIn, .firstMark, .secondDay])
    }

    func testTurningOffDropsTheRequestInFlightAndOnAgainNeverResendsOptedIn() async throws {
        let sender = ScriptedSender()
        let (counts, _) = try make(sender: sender)
        counts.recordUserMark()
        counts.choose(.share)
        await counts.waitForSendingForTesting()
        XCTAssertEqual(counts.state.sent, [.optedIn, .firstMark])

        let (held, clock) = try make(sender: sender, defaults: try makeDefaults())
        await sender.holdNextRequest()
        held.choose(.share)
        while !(await sender.isHolding) { await Task.yield() }
        held.choose(.dontShare)
        await sender.release()
        await held.waitForSendingForTesting()
        XCTAssertTrue(held.state.sent.isEmpty, "a result arriving after Don't Share is dropped")
        clock.advance(hours: 1)
        held.choose(.share)
        await held.waitForSendingForTesting()
        XCTAssertEqual(held.state.sent, [.optedIn])

        // Off and on again after it was sent: opted_in never repeats.
        let before = await sender.events.count
        held.choose(.dontShare)
        held.choose(.share)
        await held.waitForSendingForTesting()
        let after = await sender.events.count
        XCTAssertEqual(after, before)
    }

    func testFailedOptedInHoldsBackFirstMarkUntilTheNextLaunch() async throws {
        let defaults = try makeDefaults()
        let sender = ScriptedSender([.retryLater])
        let (counts, _) = try make(sender: sender, defaults: defaults)
        counts.recordUserMark()
        counts.choose(.share)
        await counts.waitForSendingForTesting()
        var events = await sender.events
        XCTAssertEqual(events, [.optedIn], "no retry loop, and first_mark waits")
        XCTAssertTrue(counts.state.sent.isEmpty)
        // More marks are not milestones: no new attempt this launch.
        counts.recordUserMark()
        await counts.waitForSendingForTesting()
        events = await sender.events
        XCTAssertEqual(events.count, 1)

        // The next launch tries once more.
        let relaunched = UsageCounts(defaults: defaults, sender: sender)
        relaunched.prepareForLaunch { XCTFail("decided at the first launch"); return true }
        await relaunched.waitForSendingForTesting()
        events = await sender.events
        XCTAssertEqual(events, [.optedIn, .optedIn, .firstMark])
    }

    func testForbiddenAndNotFoundAreRetriedAtTheNextLaunch() async throws {
        for status in [403, 404] {
            let defaults = try makeDefaults()
            let sender = ScriptedSender([UsageCountsDelivery(status: status)])
            let (counts, _) = try make(sender: sender, defaults: defaults)
            counts.choose(.share)
            await counts.waitForSendingForTesting()
            XCTAssertTrue(counts.state.refused.isEmpty, "\(status)")
            let relaunched = UsageCounts(defaults: defaults, sender: sender)
            relaunched.prepareForLaunch { false }
            await relaunched.waitForSendingForTesting()
            XCTAssertEqual(relaunched.state.sent, [.optedIn], "\(status)")
        }
    }

    func testBadRequestIsNotRetriedAndDoesNotBlockTheNextEvent() async throws {
        let defaults = try makeDefaults()
        let sender = ScriptedSender([.refused(status: 400)])
        let (counts, _) = try make(sender: sender, defaults: defaults)
        counts.recordUserMark()
        counts.choose(.share)
        await counts.waitForSendingForTesting()
        XCTAssertEqual(counts.state.refused, [.optedIn])
        XCTAssertEqual(counts.state.sent, [.firstMark])
        let relaunched = UsageCounts(defaults: defaults, sender: sender)
        relaunched.prepareForLaunch { false }
        await relaunched.waitForSendingForTesting()
        let events = await sender.events
        XCTAssertEqual(events, [.optedIn, .firstMark])
    }

    func testNoSenderRecordsLocallyOnly() async throws {
        let (counts, _) = try make(sender: nil)
        counts.choose(.share)
        counts.recordUserMark()
        await counts.waitForSendingForTesting()
        XCTAssertNotNil(counts.state.optIn)
        XCTAssertNotNil(counts.state.firstMark)
        XCTAssertTrue(counts.state.sent.isEmpty)
    }

    func testStatePersistsAcrossLaunches() throws {
        let defaults = try makeDefaults()
        let (counts, _) = try make(sender: nil, defaults: defaults)
        counts.choose(.dontShare)
        counts.recordUserMark()
        let relaunched = UsageCounts(defaults: defaults, sender: nil)
        XCTAssertEqual(relaunched.state, counts.state)
        XCTAssertEqual(relaunched.consent, .dontShare)
    }

    // MARK: - SessionStore

    /// Welcome's panel keeps its "What's sent" link in every language,
    /// and the link opens that language's privacy page.
    func testWelcomePanelLinksToThePrivacyPageInEveryLanguage() throws {
        let key: L10n.Message = "Six counts, each sent once, with no files or IDs. You can change this in Settings. [What’s sent]"
        let paths = ["en": "/privacy/", "es": "/es/privacy/", "zh-Hans": "/zh/privacy/",
                     "hi": "/hi/privacy/", "pt": "/pt/privacy/", "ar": "/ar/privacy/"]
        for language in L10n.supportedLanguages {
            let url = AppBuildInfo.usageCountsPrivacyURL(language: language)
            XCTAssertEqual(url.absoluteString, paths[language].map { "https://louppe.eu\($0)#usage-counts" }, language)
            let text = L10n.render(key, language: language)
            let linked = UsageCountsText.linked(text, to: url)
            let links = linked.runs.filter { $0.link != nil }
            XCTAssertEqual(links.count, 1, language)
            XCTAssertEqual(links.first?.link, url, language)
            let shown = String(linked.characters)
            XCTAssertFalse(shown.contains("[") || shown.contains("]"), language)
            XCTAssertEqual(shown.count, text.count - 2, language)
        }
        XCTAssertTrue(UsageCountsText.linked("No link here.", to: AppBuildInfo.privacyPolicyURL).runs.allSatisfy { $0.link == nil })
    }

    func testOnlyUserYesOrNoRecordsTheFirstMark() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Louppe-UsageMarks-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SessionStore(reviewDefaults: try makeDefaults(), usageCountsSender: nil)
        store.items = (0..<3).map { index in
            PhotoItem(id: "IMG_\(index).JPG", primaryURL: root.appendingPathComponent("IMG_\(index).JPG"),
                      pairedURL: nil, captureDate: nil, cameraModel: nil, lensModel: nil, fileSize: 1)
        }
        store.phase = .ready
        store.rebuildDerivedDataForTesting(sourceFolder: root)
        store.usageCounts.prepareForLaunch { false }
        store.rate(.undecided, at: 0)
        store.setStarRating(.three)
        XCTAssertNil(store.usageCounts.state.firstMark, "clears and stars are not marks")
        store.rate(.no, at: 1)
        XCTAssertNotNil(store.usageCounts.state.firstMark)
    }

    /// `verify.sh` launches in the background against the real preferences.
    /// Such a launch neither classifies the install nor records marks that
    /// the next normal launch would send.
    func testBackgroundLaunchPreparesNothingAndRecordsNoMarks() throws {
        let defaults = try makeDefaults()
        let (store, root) = try readyStore(defaults: defaults)
        defer { try? FileManager.default.removeItem(at: root) }
        store.prepareUserAsksForLaunch(environment: ["LOUPPE_BACKGROUND_LAUNCH": "1"])
        XCTAssertFalse(store.usageCounts.isPrepared)
        XCTAssertFalse(store.supportAsks.isActive)
        store.rate(.no, at: 0)
        store.rate(.yes, at: 1)
        XCTAssertEqual(store.usageCounts.state, UsageCountsState())
        XCTAssertNil(defaults.data(forKey: UsageCounts.stateKey))
    }

    func testAMarkThatRecordsNoMilestonePublishesNothing() throws {
        let (counts, clock) = try make(sender: nil)
        counts.recordUserMark()
        var changes = 0
        let observation = counts.objectWillChange.sink { changes += 1 }
        defer { observation.cancel() }
        counts.recordUserMark()
        clock.advance(hours: 1)
        counts.recordUserMark()
        XCTAssertEqual(changes, 0)
        clock.advance(hours: 30)
        counts.recordUserMark()
        XCTAssertEqual(changes, 1, "second_day publishes once")
        XCTAssertNotNil(counts.state.secondDay)
    }

    /// Undo puts back an earlier Yes; that is not the photographer's mark.
    /// Louppe has no Redo.
    func testUndoRecordsNoMark() throws {
        let (store, root) = try readyStore(defaults: try makeDefaults())
        defer { try? FileManager.default.removeItem(at: root) }
        store.rate(.yes, at: 0)
        store.rate(.no, at: 0)
        store.usageCounts.prepareForLaunch { false }
        store.undo()
        XCTAssertEqual(store.items[0].rating, .yes)
        XCTAssertNil(store.usageCounts.state.firstMark)
    }

    /// A Yes read back from the folder's sidecar when it reopens is not a mark.
    func testDecisionRestoredFromTheSidecarRecordsNoMark() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Louppe-UsageSidecar-\(UUID())")
        let photos = root.appendingPathComponent("Photos", isDirectory: true)
        let backup = root.appendingPathComponent("Backup", isDirectory: true)
        try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let png = try XCTUnwrap(Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
        try png.write(to: photos.appendingPathComponent("A.png"))

        let first = SessionStore(persistence: SessionPersistence(backupDirectory: backup),
                                 saveTrailingDelay: 0.01, saveMaximumDelay: 0.02,
                                 reviewDefaults: try makeDefaults(), usageCountsSender: nil)
        first.openFolder(photos)
        try await waitForOneReadyItem(first)
        first.rate(.yes, at: 0)
        let sidecar = photos.appendingPathComponent(SessionConstants.sidecarName)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        try await waitUntil {
            let saved = (try? Data(contentsOf: sidecar)).flatMap { try? decoder.decode(SessionFile.self, from: $0) }
            return saved?.entries.first?.rating == Rating.yes.rawValue
        }
        let idle = await first.waitForPersistenceIdleForTesting()
        XCTAssertTrue(idle)

        let reopened = SessionStore(persistence: SessionPersistence(backupDirectory: backup),
                                    reviewDefaults: try makeDefaults(), usageCountsSender: nil)
        reopened.usageCounts.prepareForLaunch { false }
        reopened.openFolder(photos)
        try await waitForOneReadyItem(reopened)
        XCTAssertEqual(reopened.items.first?.rating, .yes)
        XCTAssertNil(reopened.usageCounts.state.firstMark)
    }

    // MARK: - Helpers

    private func readyStore(defaults: UserDefaults) throws -> (SessionStore, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Louppe-UsageMarks-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let store = SessionStore(reviewDefaults: defaults, usageCountsSender: nil)
        store.items = (0..<3).map { index in
            PhotoItem(id: "IMG_\(index).JPG", primaryURL: root.appendingPathComponent("IMG_\(index).JPG"),
                      pairedURL: nil, captureDate: nil, cameraModel: nil, lensModel: nil, fileSize: 1)
        }
        store.phase = .ready
        store.rebuildDerivedDataForTesting(sourceFolder: root)
        return (store, root)
    }

    private func waitForOneReadyItem(_ store: SessionStore) async throws {
        try await waitUntil {
            if case .ready = store.phase { return store.items.count == 1 }
            return false
        }
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !condition() {
            guard ContinuousClock.now < deadline else { return XCTFail("timed out") }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private func make(sender: (any UsageCountsSending)?, defaults: UserDefaults? = nil)
        throws -> (UsageCounts, TestClock) {
        let clock = TestClock(start)
        let counts = UsageCounts(defaults: try defaults ?? makeDefaults(), sender: sender,
                                 now: { clock.now }, calendar: calendar, channel: .direct)
        counts.prepareForLaunch { false }
        return (counts, clock)
    }

    private func makeDefaults() throws -> UserDefaults {
        let suite = "UsageCountsTests.\(UUID().uuidString)"
        suites.append(suite)
        return try XCTUnwrap(UserDefaults(suiteName: suite))
    }
}
