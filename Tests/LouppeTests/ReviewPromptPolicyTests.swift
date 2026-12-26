import XCTest
@testable import Louppe

@MainActor
final class ReviewPromptPolicyTests: XCTestCase {
    private let firstDay = Date(timeIntervalSince1970: 1_800_000_000)
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    func testRequiresThreeFinishedJobsAndTwoDifferentCalendarDays() {
        var policy = ReviewPromptPolicy()
        XCTAssertFalse(record(&policy, day: 0))
        XCTAssertFalse(record(&policy, day: 1))
        XCTAssertTrue(record(&policy, day: 1))
        XCTAssertEqual(policy.finishedJobs, 3)
        XCTAssertEqual(policy.finishedJobDays.count, 2)
    }

    func testAnyNumberOfJobsOnOneDayIsInsufficientAndCountersStayBounded() {
        var policy = ReviewPromptPolicy()
        for _ in 0..<20 { XCTAssertFalse(record(&policy, day: 0)) }
        XCTAssertEqual(policy.finishedJobs, 3)
        XCTAssertEqual(policy.finishedJobDays.count, 1)
        XCTAssertTrue(record(&policy, day: 1))
        XCTAssertTrue(record(&policy, day: 2))
        XCTAssertEqual(policy.finishedJobs, 3)
        XCTAssertEqual(policy.finishedJobDays.count, 2)
    }

    func testCalendarDayBoundaryCountsWithoutWaitingTwentyFourHours() {
        var policy = ReviewPromptPolicy()
        let midnight = calendar.startOfDay(for: firstDay)
        XCTAssertFalse(policy.record(copy(), version: "1.13.0", date: midnight.addingTimeInterval(-60), calendar: calendar))
        XCTAssertFalse(policy.record(copy(), version: "1.13.0", date: midnight.addingTimeInterval(-30), calendar: calendar))
        XCTAssertTrue(policy.record(copy(), version: "1.13.0", date: midnight, calendar: calendar))
    }

    func testProgressCarriesAcrossVersions() {
        var policy = ReviewPromptPolicy()
        XCTAssertFalse(record(&policy, day: 0, version: "1.14.0"))
        XCTAssertFalse(record(&policy, day: 0, version: "1.14.1"))
        XCTAssertTrue(record(&policy, day: 1, version: "1.15.0"))
        XCTAssertEqual(policy.finishedJobs, 3)
        XCTAssertEqual(policy.finishedJobDays.count, 2)
    }

    func testAsksAtMostOncePerVersion() {
        var policy = eligiblePolicy()
        policy.lastRequestedVersion = "1.13.0"
        XCTAssertFalse(policy.isEligible(version: "1.13.0", at: firstDay))
        XCTAssertFalse(record(&policy, day: 2))
        XCTAssertEqual(policy.lastRequestedVersion, "1.13.0")
        // The next version may ask again at its next finished job.
        XCTAssertTrue(policy.isEligible(version: "1.14.0", at: firstDay))
        XCTAssertTrue(record(&policy, day: 3, version: "1.14.0"))
    }

    func testRequestsAreAtLeastFourteenDaysApart() {
        var policy = eligiblePolicy()
        let request = firstDay.addingTimeInterval(86_400)
        policy.lastRequestedVersion = "1.15.0"
        policy.lastRequestDate = request
        XCTAssertFalse(policy.isEligible(version: "1.16.0", at: request.addingTimeInterval(13 * 86_400)))
        XCTAssertFalse(policy.record(copy(), version: "1.16.0", date: request.addingTimeInterval(13 * 86_400), calendar: calendar))
        XCTAssertTrue(policy.isEligible(version: "1.16.0", at: request.addingTimeInterval(14 * 86_400)))
        XCTAssertFalse(policy.isEligible(version: "1.16.0", at: request.addingTimeInterval(-86_400)),
                       "a clock set back before the request")
        // A request from before 1.16 has no stored date: only the version rule applies.
        policy.lastRequestDate = nil
        XCTAssertTrue(policy.isEligible(version: "1.16.0", at: request))
    }

    func testEveryCleanFinishedJobTypeCounts() {
        let jobs: [(String, ReviewPromptJob)] = [
            ("Copy", copy()),
            ("Move", .export(exportOutcome(mode: .move))),
            ("Rename/Organize", .sourceOperation(sourceOutcome())),
            ("Clean Up No", .cleanUp(trashResult(), mode: .trashNo)),
            ("Clean Up keep Yes", .cleanUp(trashResult(), mode: .keepOnlyYes)),
            ("Clean Up paired JPEGs", .cleanUp(trashResult(), mode: .pairedJPEGs)),
            ("Clean Up paired RAWs", .cleanUp(trashResult(), mode: .pairedRAWs)),
            ("Metadata (XMP)", .metadataXMP(xmpResult())),
            ("Metadata (XMP) already current", .metadataXMP(xmpResult(created: 0, alreadyCurrent: 2))),
            ("Add to Album", .addToAlbum(albumReport()))
        ]
        for (name, job) in jobs {
            var policy = ReviewPromptPolicy()
            _ = policy.record(job, version: "1.15.0", date: firstDay, calendar: calendar)
            XCTAssertEqual(policy.finishedJobs, 1, name)
        }
    }

    func testFailedStoppedEmptyAndMidReviewJobsNeverCount() {
        let jobs: [(String, ReviewPromptJob)] = [
            ("empty Copy", .export(exportOutcome(files: 0))),
            ("failed photos", .export(exportOutcome(failedPhotos: 1))),
            ("inconsistent photos", .export(exportOutcome(inconsistentPhotos: 1))),
            ("stopped Copy", .export(exportOutcome(cancelled: true))),
            ("journal failure", .export(exportOutcome(journalFailure: true))),
            ("recovery", .export(exportOutcome(recoveryRequired: true))),
            ("failure message", .export(exportOutcome(failureMessage: "Copy failed"))),
            ("export metadata mode", .export(exportOutcome(mode: .metadataXMP))),
            ("rename failures", .sourceOperation(sourceOutcome(failedItems: 1))),
            ("rename message", .sourceOperation(sourceOutcome(message: "Stopped"))),
            ("nothing moved", .sourceOperation(sourceOutcome(movedFiles: 0))),
            ("restore", .sourceOperation(sourceOutcome(wasUndo: true))),
            ("⌘⌫ selection", .cleanUp(trashResult(), mode: .selection)),
            ("Clean Up nothing trashed", .cleanUp(trashResult(trashed: 0), mode: .trashNo)),
            ("Clean Up failed", .cleanUp(trashResult(failedPhotos: 1), mode: .trashNo)),
            ("Clean Up inconsistent", .cleanUp(trashResult(inconsistentPhotos: 1), mode: .trashNo)),
            ("Clean Up stale", .cleanUp(trashResult(stale: true), mode: .trashNo)),
            ("Clean Up journal", .cleanUp(trashResult(journalFailure: true), mode: .trashNo)),
            ("Clean Up recovery", .cleanUp(trashResult(requiresRecovery: true), mode: .trashNo)),
            ("kept JPEGs unreadable", .cleanUp(trashResult(), mode: .pairedRAWs, survivorsFailed: true)),
            ("XMP stopped", .metadataXMP(xmpResult(cancelled: true))),
            ("XMP failed", .metadataXMP(xmpResult(failed: 1))),
            ("XMP conflicts", .metadataXMP(xmpResult(conflicts: 1))),
            ("XMP nothing written", .metadataXMP(xmpResult(created: 0))),
            ("album stopped", .addToAlbum(albumReport(disposition: .cancelled, verified: 1))),
            ("album partial", .addToAlbum(albumReport(disposition: .partial, verified: 1))),
            ("album failed", .addToAlbum(albumReport(disposition: .failed, verified: 0)))
        ]
        for (name, job) in jobs {
            var policy = eligiblePolicy()
            let before = policy
            XCTAssertFalse(policy.record(job, version: "1.14.0", date: firstDay, calendar: calendar), name)
            XCTAssertEqual(policy, before, "\(name) must neither count nor reset progress")
        }
        var policy = ReviewPromptPolicy()
        XCTAssertFalse(policy.record(copy(), version: "", date: firstDay))
        XCTAssertEqual(policy, ReviewPromptPolicy())
    }

    func testXMPProblemsPreventAnOtherwiseSuccessfulCopyFromCounting() {
        let clean = ExportWorker.XMPResultSummary(plan:
            XMPExportPreparedPlan(selectedItemCount: 1, physicalFileCount: 1, families: []))
        for problem in [\ExportWorker.XMPResultSummary.unsupported, \.skipped, \.conflicts, \.failed] {
            var summary = clean
            summary[keyPath: problem] = 1
            var policy = ReviewPromptPolicy()
            XCTAssertFalse(policy.record(.export(exportOutcome(xmpSummary: summary)), version: "1.13.0", date: firstDay))
            XCTAssertEqual(policy.finishedJobs, 0)
        }
    }

    /// A request from before 1.16 stored only its version (the literal key
    /// 1.13–1.15 shipped). The first launch of 1.16 dates it once, so the
    /// 14-day gap and the support letter's 7-day wait count from that launch.
    func testRequestWithoutADateIsDatedOnceAtLaunchAndBothGapsCountFromIt() throws {
        let domain = "ReviewPromptPolicyTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        defaults.set("1.15.0", forKey: "louppe.appStoreReview.lastRequestedVersion")
        SessionStore(reviewDefaults: defaults, usageCountsSender: nil)
            .prepareUserAsksForLaunch(environment: [:], now: firstDay)
        SessionStore(reviewDefaults: defaults, usageCountsSender: nil)
            .prepareUserAsksForLaunch(environment: [:], now: firstDay.addingTimeInterval(86_400))
        let dated = try XCTUnwrap(defaults.object(forKey: "louppe.appStoreReview.lastRequestDate") as? Date)
        XCTAssertEqual(dated, firstDay, "the next launch keeps the first date")

        var policy = eligiblePolicy()
        policy.lastRequestedVersion = "1.15.0"
        policy.lastRequestDate = dated
        XCTAssertFalse(policy.isEligible(version: "1.16.0", at: firstDay.addingTimeInterval(13 * 86_400)))
        XCTAssertTrue(policy.isEligible(version: "1.16.0", at: firstDay.addingTimeInterval(14 * 86_400)))

        // Otherwise due, so only the rating gap can hold it.
        var history = SupportLetterHistory()
        for day in 0..<5 { _ = history.recordSorting(at: firstDay.addingTimeInterval(Double(day - 60) * 86_400), calendar: calendar) }
        XCTAssertNil(history.letter(version: "1.17.0", isExistingInstall: true, lastRatingRequest: dated,
                                    at: firstDay.addingTimeInterval(6 * 86_400)))
        XCTAssertEqual(history.letter(version: "1.17.0", isExistingInstall: true, lastRatingRequest: dated,
                                      at: firstDay.addingTimeInterval(7 * 86_400)), .support)
        #if APP_STORE
        XCTAssertEqual(AppStoreReviewPrompt(defaults: defaults).policy.lastRequestDate, firstDay)
        #endif
    }

    func testNoEarlierRequestStoresNoDate() throws {
        let domain = "ReviewPromptPolicyTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        SessionStore(reviewDefaults: defaults, usageCountsSender: nil)
            .prepareUserAsksForLaunch(environment: [:], now: firstDay)
        XCTAssertNil(defaults.object(forKey: "louppe.appStoreReview.lastRequestDate"))
    }

    #if APP_STORE
    func testProgressAndRequestAttemptSurviveCoordinatorRecreationInLocalDefaults() throws {
        let (defaults, domain) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: domain) }
        let prompt = AppStoreReviewPrompt(defaults: defaults)
        prompt.recordCompletion(copy(), version: "1.13.0", date: firstDay)
        prompt.recordCompletion(copy(), version: "1.13.0", date: firstDay)
        let recreated = AppStoreReviewPrompt(defaults: defaults)
        XCTAssertEqual(recreated.policy.finishedJobs, 2)
        recreated.recordCompletion(copy(), version: "1.13.0", date: firstDay.addingTimeInterval(86_400))
        XCTAssertTrue(recreated.policy.isEligible(version: "1.13.0", at: firstDay))
        defaults.set("1.13.0", forKey: AppStoreReviewPrompt.Keys.lastRequestedVersion)
        XCTAssertFalse(AppStoreReviewPrompt(defaults: defaults).policy.isEligible(version: "1.13.0", at: firstDay))
    }

    /// Progress stored under an older version, when each version restarted
    /// it, carries into the next finished job. Literal keys: the ones 1.13–1.15
    /// shipped, which installed copies still hold.
    func testStoredProgressFromAnEarlierVersionIsKept() throws {
        let (defaults, domain) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: domain) }
        defaults.set("1.14.0", forKey: "louppe.appStoreReview.version")
        defaults.set(2, forKey: "louppe.appStoreReview.successfulCopies")
        defaults.set([calendar.startOfDay(for: firstDay)], forKey: "louppe.appStoreReview.successfulCopyDays")
        let prompt = AppStoreReviewPrompt(defaults: defaults)
        XCTAssertEqual(prompt.policy.finishedJobs, 2)
        prompt.recordCompletion(.cleanUp(trashResult(), mode: .trashNo), version: "1.15.0",
                                date: firstDay.addingTimeInterval(86_400))
        XCTAssertTrue(prompt.policy.isEligible(version: "1.15.0", at: firstDay))
        XCTAssertNil(defaults.object(forKey: "louppe.appStoreReview.version"))
    }

    private func makeDefaults() throws -> (UserDefaults, String) {
        let domain = "ReviewPromptPolicyTests.\(UUID().uuidString)"
        return (try XCTUnwrap(UserDefaults(suiteName: domain)), domain)
    }
    #endif

    private func eligiblePolicy() -> ReviewPromptPolicy {
        var policy = ReviewPromptPolicy()
        _ = record(&policy, day: 0)
        _ = record(&policy, day: 0)
        _ = record(&policy, day: 1)
        return policy
    }

    private func record(_ policy: inout ReviewPromptPolicy, day: Double, version: String = "1.13.0") -> Bool {
        policy.record(copy(), version: version, date: firstDay.addingTimeInterval(day * 86_400), calendar: calendar)
    }

    private func copy() -> ReviewPromptJob { .export(exportOutcome()) }

    private func exportOutcome(
        mode: ExportMode = .copy, files: Int = 1,
        failedPhotos: Int = 0, inconsistentPhotos: Int = 0,
        cancelled: Bool = false, journalFailure: Bool = false,
        recoveryRequired: Bool = false, failureMessage: String? = nil,
        xmpSummary: ExportWorker.XMPResultSummary? = nil
    ) -> ExportManager.Outcome {
        let destination = URL(fileURLWithPath: "/private/tmp/rating-policy-destination")
        return ExportManager.Outcome(
            mode: mode, files: files, failedPhotos: failedPhotos,
            inconsistentPhotos: inconsistentPhotos, cancelled: cancelled,
            cancellationReason: cancelled ? .userConfirmed : nil,
            journalFailure: journalFailure, recoveryRequired: recoveryRequired,
            failureMessage: failureMessage, destination: destination,
            destinations: [destination], xmpSummary: xmpSummary
        )
    }

    private func sourceOutcome(movedFiles: Int = 2, failedItems: Int = 0, message: String? = nil,
                               wasUndo: Bool = false) -> SourceOrganizationOutcome {
        SourceOrganizationOutcome(movedFiles: movedFiles, failedItems: failedItems, message: message, wasUndo: wasUndo)
    }

    private func trashResult(
        trashed: Int = 1, stale: Bool = false, failedPhotos: Int = 0, inconsistentPhotos: Int = 0,
        journalFailure: Bool = false, requiresRecovery: Bool = false
    ) -> TrashBatchResult {
        let file = PhotoFile(id: "NO.JPG", url: URL(fileURLWithPath: "/absent-louppe-rating/NO.JPG"),
                             captureDate: nil, cameraModel: nil, lensModel: nil, fileSize: 1, rating: .no)
        let snapshot = TrashedPhotoSnapshot(index: 0, item: PhotoItem(primaryFile: file), files: [])
        return TrashBatchResult(
            succeeded: Array(repeating: snapshot, count: trashed),
            stalePhotos: stale ? [StaleCleanUpPhoto(itemID: "NO.JPG", displayName: "NO.JPG")] : [],
            failedPhotos: failedPhotos, inconsistentPhotos: inconsistentPhotos,
            journalFailure: journalFailure, requiresRecovery: requiresRecovery
        )
    }

    private func xmpResult(created: Int = 1, alreadyCurrent: Int = 0, conflicts: Int = 0, failed: Int = 0,
                           cancelled: Bool = false) -> XMPPublicationResult {
        XMPPublicationResult(created: created, updated: 0, alreadyCurrent: alreadyCurrent, skipped: 0,
                             conflicts: conflicts, failed: failed, cancelled: cancelled, details: [])
    }

    private func albumReport(disposition: PhotosOrganizationReport.Disposition = .completed,
                             verified: Int = 2) -> PhotosOrganizationReport {
        PhotosOrganizationReport(disposition: disposition, requested: 2, verified: verified, alreadyPresent: 0,
                                 missing: 0, uncertain: 0, unprocessed: 2 - verified, destinationPath: "Trips")
    }
}
