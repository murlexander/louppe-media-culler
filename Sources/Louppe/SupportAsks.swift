import Foundation

/// Everything Louppe asks of the photographer beyond the work itself. At most
/// one kind shows per app launch.
enum UserAsk: Equatable, Sendable {
    /// The Welcome row asking whether to share usage counts.
    case usageCountsConsent
    /// Store build: Apple's rating request.
    case ratingRequest
    /// A support note in a finished job's result panel.
    case supportNote
}

/// The launch's ask, once one has shown. Pure.
struct UserAskSession: Equatable {
    private(set) var shown: UserAsk?

    func allows(_ ask: UserAsk) -> Bool { shown == nil || shown == ask }

    mutating func show(_ ask: UserAsk) {
        guard allows(ask) else { return }
        shown = ask
    }
}

/// The one-line support note in a clean finished job's result panel.
enum SupportNoteKind: Equatable, Sendable {
    /// Store build: "Leave a Tip…" opens the StoreKit tip window.
    case tip
    #if !APP_STORE
    /// Direct build only: "Star on GitHub" and "Support Louppe" (Revolut).
    case starOrTip
    #endif

    static var current: Self {
        #if APP_STORE
        .tip
        #else
        .starOrTip
        #endif
    }
}

/// Local progress toward the support note, separate from the rating
/// request's. Pure; the note shows at most once per install.
struct SupportNoteProgress: Equatable {
    var finishedJobs = 0
    var finishedJobDays: [Date] = []
    var wasShown = false

    /// No tip note within a week after a rating request.
    static let tipDelayAfterRatingRequest: TimeInterval = 7 * 86_400

    /// Counts a clean finished job (`ReviewPromptJob.counts`); bounded at
    /// three jobs and three days.
    mutating func record(_ job: ReviewPromptJob, date: Date, calendar: Calendar = .current) {
        guard job.counts else { return }
        finishedJobs = min(finishedJobs + 1, 3)
        if finishedJobDays.count < 3,
           !finishedJobDays.contains(where: { calendar.isDate($0, inSameDayAs: date) }) {
            finishedJobDays.append(calendar.startOfDay(for: date))
        }
    }

    /// Store tip: finished jobs on three different days and a week after any
    /// rating request. Direct note: three jobs on two days, like the rating
    /// request. A clock set back before the request counts as too soon.
    func isEligible(_ kind: SupportNoteKind, lastRatingRequest: Date?, at date: Date) -> Bool {
        guard !wasShown else { return false }
        switch kind {
        case .tip:
            return finishedJobDays.count >= 3
                && lastRatingRequest.map { date.timeIntervalSince($0) >= Self.tipDelayAfterRatingRequest } ?? true
        #if !APP_STORE
        case .starOrTip:
            return finishedJobs >= 3 && finishedJobDays.count >= 2
        #endif
        }
    }
}

/// The note offered with one result panel.
struct SupportNotePresentation: Equatable {
    let kind: SupportNoteKind
    let noticeID: UUID
}

/// Owns the launch's ask and the support note's stored progress. Inactive
/// until the app launches it, so test and capture stores leave their
/// defaults alone.
@MainActor
final class SupportAsks: ObservableObject {
    enum Keys {
        static let finishedJobs = "louppe.supportNote.finishedJobs"
        static let finishedJobDays = "louppe.supportNote.finishedJobDays"
        static let wasShown = "louppe.supportNote.shown"
        static let consentWasShown = "louppe.usageCounts.asked"
    }

    @Published private(set) var session = UserAskSession()
    private(set) var isActive = false
    private let defaults: UserDefaults
    private let calendar: Calendar

    init(defaults: UserDefaults, calendar: Calendar = .current) {
        self.defaults = defaults
        self.calendar = calendar
    }

    func activate() { isActive = true }

    var progress: SupportNoteProgress {
        SupportNoteProgress(
            finishedJobs: min(max(defaults.integer(forKey: Keys.finishedJobs), 0), 3),
            finishedJobDays: Array((defaults.array(forKey: Keys.finishedJobDays) as? [Date] ?? []).prefix(3)),
            wasShown: defaults.bool(forKey: Keys.wasShown))
    }

    func allows(_ ask: UserAsk) -> Bool { session.allows(ask) }

    func didShow(_ ask: UserAsk) { session.show(ask) }

    /// The Welcome row stays until it is answered but takes only the first
    /// launch that shows it, so leaving it unanswered never holds back a
    /// rating request or the support note.
    func consentRowDidAppear() {
        guard !defaults.bool(forKey: Keys.consentWasShown) else { return }
        defaults.set(true, forKey: Keys.consentWasShown)
        session.show(.usageCountsConsent)
    }

    func recordFinishedJob(_ job: ReviewPromptJob, date: Date = .now) {
        guard isActive, job.counts else { return }
        var progress = progress
        progress.record(job, date: date, calendar: calendar)
        defaults.set(progress.finishedJobs, forKey: Keys.finishedJobs)
        defaults.set(progress.finishedJobDays, forKey: Keys.finishedJobDays)
    }

    /// The note for a clean finished job's panel, if one is due. A rating
    /// request waiting for this panel to close goes first.
    func note(_ kind: SupportNoteKind, ratingRequestPending: Bool, lastRatingRequest: Date?,
              at date: Date = .now) -> SupportNoteKind? {
        guard isActive, !ratingRequestPending, session.allows(.supportNote),
              progress.isEligible(kind, lastRatingRequest: lastRatingRequest, at: date) else { return nil }
        return kind
    }

    /// Showing the note once uses it up.
    func noteDidAppear() {
        session.show(.supportNote)
        defaults.set(true, forKey: Keys.wasShown)
    }
}
