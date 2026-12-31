import Foundation
import Observation
import StoreKit

/// One of the five anonymous counts. Each is sent at most once, and only after he chose Share.
/// The Mac app has the same rules (`UsageCounts`), and the same server adds them up.
enum Count: String, Codable, CaseIterable, Sendable {
    /// He chose Share for the first time.
    case optedIn = "opted_in"
    /// The first Yes or No.
    case firstMark = "first_mark"
    /// A Yes or No on a later day, 12 hours to 30 days after the first.
    case secondDay = "second_day"
    /// The first import, album, share or deletion that finished as he asked.
    case firstFinish = "first_finish"
    /// The first photos opened from a camera or card.
    case firstCamera = "first_camera"
}

/// What has happened, what he answered and what was sent.
struct CountHistory: Equatable, Codable {
    enum Answer: String, Codable, Sendable { case share, dontShare }

    static let secondDay: ClosedRange<TimeInterval> = 12 * 3_600...30 * 86_400

    var answer: Answer?
    /// The question was on screen. It comes once, whatever he does with it.
    var wasAsked = false
    var dates: [Count: Date] = [:]
    /// Taken or turned down for good by the server.
    var finished: Set<Count> = []

    /// Returns false when it changes nothing.
    mutating func happened(_ count: Count, at date: Date, calendar: Calendar) -> Bool {
        guard dates[count] == nil else { return count == .firstMark && marked(at: date, calendar: calendar) }
        dates[count] = date
        return true
    }

    /// A clock that was set back makes no second day.
    private mutating func marked(at date: Date, calendar: Calendar) -> Bool {
        guard let first = dates[.firstMark], dates[.secondDay] == nil, Self.secondDay.contains(date.timeIntervalSince(first)),
              !calendar.isDate(date, inSameDayAs: first) else { return false }
        dates[.secondDay] = date
        return true
    }

    /// What happened before he chose Share is sent too.
    var next: Count? { answer == .share ? Count.allCases.first { dates[$0] != nil && !finished.contains($0) } : nil }

    /// The whole request: the count, that it comes from iPhone or iPad, and a week. `second_day` has the week of the first mark.
    func body(of count: Count) -> [String: String]? {
        dates[count == .secondDay ? .firstMark : count].map { ["event": count.rawValue, "channel": "ios", "cohort": Self.week(of: $0)] }
    }

    /// Such as 2026-W52, in UTC.
    static func week(of date: Date) -> String {
        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = .gmt
        let parts = calendar.dateComponents([.yearForWeekOfYear, .weekOfYear], from: date)
        return String(format: "%04d-W%02d", parts.yearForWeekOfYear ?? 0, parts.weekOfYear ?? 0)
    }
}

/// Keeps the counts, asks once whether to share them, and sends them.
@MainActor @Observable
final class Counts {
    static let key = "counts"
    /// Asks once more, right before it sends, whether he still shares. Answers whether the count needs no other try.
    typealias Send = @Sendable ([String: String], _ isWanted: @MainActor @Sendable () -> Bool) async -> Bool

    /// The question belongs to this visit: he sorted photos in an earlier one and has not been asked.
    private(set) var isDue = false
    private(set) var history = CountHistory()
    @ObservationIgnored private var hasBegun = false
    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored private let calendar: Calendar
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let send: Send?
    @ObservationIgnored private(set) var sending: Task<Void, Never>?

    /// Without `defaults` nothing is counted, asked or saved, and without `send` nothing leaves the device.
    init(defaults: UserDefaults?, calendar: Calendar = .current, now: @escaping () -> Date = { Date() }, send: Send? = nil) {
        self.defaults = defaults
        self.calendar = calendar
        self.now = now
        self.send = send
    }

    /// Reads what was saved and says whether to ask in this visit. Whatever comes first does it, so that nothing is ever
    /// saved over what has not been read. Sending is left to `sendNext`.
    func begin() {
        guard !hasBegun else { return }
        hasBegun = true
        if let saved = defaults?.data(forKey: Self.key).flatMap({ try? JSONDecoder().decode(CountHistory.self, from: $0) }) { history = saved }
        ask()
    }

    func newVisit() {
        begin()
        ask()
        sendNext()
    }

    private func ask() {
        let isDue = defaults != nil && history.answer == nil && !history.wasAsked && history.dates[.firstMark] != nil
        if self.isDue != isDue { self.isDue = isDue }
    }

    /// He is on his way to his photos, so not in this visit.
    func postpone() { begin(); if isDue { isDue = false } }

    func showed() {
        begin()
        isDue = false
        history.wasAsked = true
        save()
    }

    var isSharing: Bool {
        get { history.answer == .share }
        set {
            begin()
            isDue = false
            history.answer = newValue ? .share : .dontShare
            if newValue { _ = history.happened(.optedIn, at: now(), calendar: calendar) }
            save()
            sendNext()
        }
    }

    func happened(_ count: Count) {
        guard defaults != nil else { return }
        begin()
        var history = history
        guard history.happened(count, at: now(), calendar: calendar) else { return }
        self.history = history
        save()
        sendNext()
    }

    /// One after the other. What fails waits for the next count or visit. If he turns it off, the one on its
    /// way is still noted as sent, or it would go out again once he turns it on, and no other follows.
    func sendNext() {
        guard sending == nil, let send, history.next != nil else { return }
        sending = Task {
            while let count = history.next, let body = history.body(of: count) {
                guard await send(body, { self.isSharing }) else { break }
                history.finished.insert(count)
                save()
            }
            sending = nil
        }
    }

    private func save() {
        guard let defaults, let data = try? JSONEncoder().encode(history) else { return }
        defaults.set(data, forKey: Self.key)
    }
}

/// The only place in the app that talks to a server. The request has no cookies, no ID, and no version or language of the device.
enum CountServer {
    static let address = URL(string: "https://louppe-counts.alex-markin.com/v1/count")!

    static func request(_ body: [String: String]) -> URLRequest {
        var request = URLRequest(url: address, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.httpMethod = "POST"
        request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Louppe", forHTTPHeaderField: "User-Agent")
        request.setValue("en", forHTTPHeaderField: "Accept-Language")
        request.httpBody = try? JSONEncoder().encode(body)
        return request
    }

    /// Only from the App Store: TestFlight and App Review have a test environment.
    static func send(_ body: [String: String], isWanted: @MainActor @Sendable () -> Bool) async -> Bool {
        guard case .verified(let app) = try? await AppTransaction.shared, app.environment == .production, await isWanted() else { return false }
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        guard let (_, response) = try? await session.data(for: request(body)), let status = (response as? HTTPURLResponse)?.statusCode else { return false }
        return isFinal(status)
    }

    /// Taken, or turned down for good.
    static func isFinal(_ status: Int) -> Bool { (200..<300).contains(status) || status == 400 || status == 405 }
}
