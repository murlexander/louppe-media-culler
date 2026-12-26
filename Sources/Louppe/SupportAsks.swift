import Foundation

/// Everything Louppe asks of the photographer beyond the work itself. At most
/// one kind shows per app launch.
enum UserAsk: Equatable, Sendable {
    /// Welcome's panel asking whether to share usage counts.
    case usageCountsConsent
    /// Store build: Apple's rating request.
    case ratingRequest
    /// Alex's letter on Welcome.
    case supportLetter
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

/// Alex's personal note asking for support, in its own sheet on Welcome and
/// never beside a job's result.
enum SupportLetter: String, Identifiable, Sendable {
    /// For people who updated to 1.16: what is new, then the ask.
    case release116
    /// The first one for everyone else who sorts regularly.
    case support
    /// Every later one, with Don’t Ask Again.
    case again

    var id: String { rawValue }

    static func isRelease116(_ version: String) -> Bool {
        version == "1.16" || version.hasPrefix("1.16.")
    }
}

/// Where the letter's button leads.
enum SupportRoute: Equatable, Sendable {
    /// Store build: the StoreKit tip window.
    case tip
    #if !APP_STORE
    /// Direct build only: Revolut, with GitHub beside it.
    case direct
    #endif

    static var current: Self {
        #if APP_STORE
        .tip
        #else
        .direct
        #endif
    }
}

/// Local history behind the letter: the days someone sorted photos, and what
/// they answered. Pure.
struct SupportLetterHistory: Equatable, Codable {
    /// Days with a Yes or No since the last letter; bounded at `sortingDaysNeeded`.
    var sortingDays: [Date] = []
    var firstSortingDay: Date?
    var lastLetter: Date?
    /// Direct build: Revolut's page was opened. Louppe can't see a payment.
    var lastSupportPage: Date?
    /// Tipped through the App Store, or chose Don’t Ask Again.
    var isOver = false

    static let sortingDaysNeeded = 5
    /// The first letter waits until two weeks after the first sorting day.
    static let firstDelay: TimeInterval = 14 * 86_400
    /// Later ones are six weeks apart, so weekly sorters see one about every
    /// six weeks and occasional ones less often.
    static let interval: TimeInterval = 42 * 86_400
    static let supportPagePause: TimeInterval = 365 * 86_400
    /// Store build: no letter within a week after a rating request.
    static let delayAfterRatingRequest: TimeInterval = 7 * 86_400

    /// True when the day is new and still counts.
    mutating func recordSorting(at date: Date, calendar: Calendar = .current) -> Bool {
        guard sortingDays.count < Self.sortingDaysNeeded,
              !sortingDays.contains(where: { calendar.isDate($0, inSameDayAs: date) }) else { return false }
        sortingDays.append(calendar.startOfDay(for: date))
        if firstSortingDay == nil { firstSortingDay = date }
        return true
    }

    mutating func recordLetter(at date: Date) {
        lastLetter = date
        sortingDays = []
    }

    /// The letter due at a launch. A clock set back counts as too soon.
    func letter(version: String, isExistingInstall: Bool, lastRatingRequest: Date?, at date: Date) -> SupportLetter? {
        guard !isOver else { return nil }
        if lastLetter == nil, isExistingInstall, SupportLetter.isRelease116(version) { return .release116 }
        guard sortingDays.count >= Self.sortingDaysNeeded,
              Self.passed(Self.supportPagePause, since: lastSupportPage, at: date),
              Self.passed(Self.delayAfterRatingRequest, since: lastRatingRequest, at: date) else { return nil }
        if let lastLetter { return Self.passed(Self.interval, since: lastLetter, at: date) ? .again : nil }
        return Self.passed(Self.firstDelay, since: firstSortingDay, at: date) ? .support : nil
    }

    private static func passed(_ interval: TimeInterval, since earlier: Date?, at date: Date) -> Bool {
        earlier.map { date.timeIntervalSince($0) >= interval } ?? true
    }
}

/// Owns the launch's ask, the letter due and its stored history. Inactive
/// until the app launches it, so test and capture stores leave their
/// defaults alone.
@MainActor
final class SupportAsks: ObservableObject {
    enum Keys {
        static let history = "louppe.supportLetter.history"
        static let consentWasShown = "louppe.usageCounts.asked"
    }

    @Published private(set) var session = UserAskSession()
    /// Decided once at launch, so nothing done now brings it up.
    @Published private(set) var dueLetter: SupportLetter?
    private(set) var isActive = false
    private(set) var history: SupportLetterHistory
    private let defaults: UserDefaults
    private let calendar: Calendar
    private let now: @MainActor () -> Date
    /// The day already counted, so each further Yes or No costs two comparisons.
    private var countedDay: DateInterval?

    init(defaults: UserDefaults, calendar: Calendar = .current, now: @escaping @MainActor () -> Date = { Date() }) {
        self.defaults = defaults
        self.calendar = calendar
        self.now = now
        history = defaults.data(forKey: Keys.history)
            .flatMap { try? JSONDecoder().decode(SupportLetterHistory.self, from: $0) } ?? SupportLetterHistory()
    }

    /// Once per launch: starts counting sorting days and picks the letter, if one is due.
    func activate(version: String, isExistingInstall: Bool, lastRatingRequest: Date?) {
        guard !isActive else { return }
        isActive = true
        dueLetter = history.letter(version: version, isExistingInstall: isExistingInstall,
                                   lastRatingRequest: lastRatingRequest, at: now())
    }

    /// The usage-counts panel shares Welcome with the letter, so it waits for
    /// a launch without one.
    func allows(_ ask: UserAsk) -> Bool {
        session.allows(ask) && (ask != .usageCountsConsent || dueLetter == nil)
    }

    func didShow(_ ask: UserAsk) { session.show(ask) }

    /// Welcome's panel stays until it is answered but takes only the first
    /// launch that shows it, so leaving it unanswered never holds back a
    /// rating request or the letter.
    func consentRowDidAppear() {
        guard !defaults.bool(forKey: Keys.consentWasShown) else { return }
        defaults.set(true, forKey: Keys.consentWasShown)
        session.show(.usageCountsConsent)
    }

    /// A Yes or No the photographer applied (`SessionStore.userDidMark`).
    func recordSorting() {
        guard isActive else { return }
        let date = now()
        if let countedDay, date >= countedDay.start, date < countedDay.end { return }
        countedDay = calendar.dateInterval(of: .day, for: date)
        if history.recordSorting(at: date, calendar: calendar) { save() }
    }

    /// Not in this launch: someone is opening a folder, or Welcome is busy.
    func postponeLetter() {
        if dueLetter != nil { dueLetter = nil }
    }

    func letterDidAppear() {
        session.show(.supportLetter)
        dueLetter = nil
        history.recordLetter(at: now())
        countedDay = nil
        save()
    }

    /// Direct build: opening Revolut's page pauses the letter for a year.
    func didOpenSupportPage() {
        history.lastSupportPage = now()
        dueLetter = nil
        save()
    }

    /// A tip through the App Store, or Don’t Ask Again.
    func endLetters() {
        dueLetter = nil
        guard !history.isOver else { return }
        history.isOver = true
        save()
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(history) else { return }
        defaults.set(data, forKey: Keys.history)
    }
}
