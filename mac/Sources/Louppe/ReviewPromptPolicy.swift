import Foundation

/// A finished job that may count toward the Store build's rating request.
/// Pure, so it compiles and is tested in every build.
enum ReviewPromptJob {
    /// Export's Copy or Move, including routing and Photos Copy.
    case export(ExportManager.Outcome)
    /// Rename or Organize from its sheet; restores never count.
    case sourceOperation(SourceOrganizationOutcome)
    /// `survivorsFailed`: Trash Paired RAWs couldn't read the JPEGs it kept.
    case cleanUp(TrashBatchResult, mode: CleanUpMode, survivorsFailed: Bool = false)
    /// Clean Up in an Apple Photos review, checked in the library.
    case photosCleanUp(isComplete: Bool, mode: CleanUpMode)
    case metadataXMP(XMPPublicationResult)
    case addToAlbum(PhotosOrganizationReport)

    /// Worker-confirmed, clean and nonempty. Failed, partial, stopped and
    /// empty jobs never count, and neither does trashing the selection
    /// (⌘⌫), which happens mid-review.
    var counts: Bool {
        switch self {
        case .export(let outcome):
            outcome.mode != .metadataXMP && outcome.files > 0
                && outcome.isClean && outcome.failureMessage == nil
        case .sourceOperation(let outcome):
            outcome.succeeded && !outcome.wasUndo && outcome.movedFiles > 0
        case .cleanUp(let result, let mode, let survivorsFailed):
            mode != .selection && !survivorsFailed && !result.succeeded.isEmpty && result.stalePhotos.isEmpty
                && result.failedPhotos == 0 && result.inconsistentPhotos == 0
                && !result.journalFailure && !result.requiresRecovery && !result.wasStopped
        case .photosCleanUp(let isComplete, let mode):
            isComplete && mode != .selection
        case .metadataXMP(let result):
            CountReportNotice(xmp: result) != nil
        case .addToAlbum(let report):
            CountReportNotice(album: report) != nil
        }
    }
}

/// Stored rating-request history, readable in every build: the Store
/// build's prompt writes it and the direct build never does.
enum ReviewPromptHistory {
    static let lastRequestedVersionKey = "louppe.appStoreReview.lastRequestedVersion"
    static let lastRequestDateKey = "louppe.appStoreReview.lastRequestDate"

    /// Before 1.16 a request stored only its version. The first launch that
    /// finds such a request stores this launch as its date, once, so the
    /// 14-day gap and the support letter's 7-day wait count from it.
    static func dateRequestWithoutDate(in defaults: UserDefaults, now: Date) {
        guard defaults.string(forKey: lastRequestedVersionKey) != nil,
              defaults.object(forKey: lastRequestDateKey) == nil else { return }
        defaults.set(now, forKey: lastRequestDateKey)
    }
}

/// Local, bounded progress that persists across versions. A request is an
/// attempt: StoreKit does not tell us whether Apple displayed its prompt.
struct ReviewPromptPolicy: Equatable {
    var finishedJobs = 0
    var finishedJobDays: [Date] = []
    var lastRequestedVersion: String?
    /// The last attempt; nil when there was none. A request from before
    /// 1.16 gets its date at the first launch of 1.16.
    var lastRequestDate: Date?

    /// No two requests closer than this, whatever the version.
    static let minimumRequestInterval: TimeInterval = 14 * 86_400

    mutating func record(
        _ job: ReviewPromptJob,
        version: String,
        date: Date,
        calendar: Calendar = .current
    ) -> Bool {
        guard !version.isEmpty, job.counts else { return false }
        finishedJobs = min(finishedJobs + 1, 3)
        if finishedJobDays.count < 2,
           !finishedJobDays.contains(where: { calendar.isDate($0, inSameDayAs: date) }) {
            finishedJobDays.append(calendar.startOfDay(for: date))
        }
        return isEligible(version: version, at: date)
    }

    /// A clock set back before the last request counts as too soon.
    func isEligible(version: String, at date: Date) -> Bool {
        !version.isEmpty && lastRequestedVersion != version
            && finishedJobs >= 3 && finishedJobDays.count >= 2
            && lastRequestDate.map { date.timeIntervalSince($0) >= Self.minimumRequestInterval } ?? true
    }
}
