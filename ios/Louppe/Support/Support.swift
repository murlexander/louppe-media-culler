import Observation
import SwiftUI

/// Alex's letter: who makes Louppe, and how to help.
enum Letter: Sendable { case first, again }

/// The days he sorted photos and what he answered. The Mac app has the same rule (`SupportLetterHistory`).
struct LetterHistory: Equatable, Codable {
    /// Days with a Yes or No since the last letter, up to the number that is needed.
    var sortingDays: [Date] = []
    var firstSortingDay: Date?
    var lastLetter: Date?
    /// He tipped, or chose Don’t Ask Again.
    var isOver = false

    static let daysNeeded = 5
    /// From the first day of sorting to the first letter: two weeks.
    static let firstWait: TimeInterval = 14 * 86_400
    /// Between letters: six weeks.
    static let wait: TimeInterval = 42 * 86_400

    /// Returns false when the day changes nothing.
    mutating func sorted(at date: Date, calendar: Calendar) -> Bool {
        guard sortingDays.count < Self.daysNeeded, !sortingDays.contains(where: { calendar.isDate($0, inSameDayAs: date) }) else { return false }
        sortingDays.append(date)
        if firstSortingDay == nil { firstSortingDay = date }
        return true
    }

    mutating func showed(at date: Date) {
        lastLetter = date
        sortingDays = []
    }

    /// A clock that was set back counts as too soon.
    func letter(at date: Date) -> Letter? {
        guard !isOver, sortingDays.count >= Self.daysNeeded, let firstSortingDay else { return nil }
        if let lastLetter { return date.timeIntervalSince(lastLetter) >= Self.wait ? .again : nil }
        return date.timeIntervalSince(firstSortingDay) >= Self.firstWait ? .first : nil
    }
}

/// Picks the letter once per visit, so that nothing done during a visit brings it up. A visit starts with the
/// app, and again when he comes back after an hour, because iOS can keep an app for days.
@MainActor @Observable
final class Support {
    static let key = "letter"
    static let newVisit: TimeInterval = 3600

    private(set) var due: Letter?
    @ObservationIgnored private(set) var history = LetterHistory()
    @ObservationIgnored private var hasBegun = false
    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored private let calendar: Calendar
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private var left: Date?
    /// The day that is counted, so that a further mark costs one comparison.
    @ObservationIgnored private var counted: DateInterval?

    /// Without `defaults` nothing is counted, asked or saved.
    init(defaults: UserDefaults?, calendar: Calendar = .current, now: @escaping () -> Date = { Date() }) {
        self.defaults = defaults
        self.calendar = calendar
        self.now = now
    }

    /// Reads what was saved and picks the letter for this visit. Whatever comes first does it, so that nothing is ever
    /// saved over what has not been read.
    func begin() {
        guard !hasBegun else { return }
        hasBegun = true
        history = defaults?.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(LetterHistory.self, from: $0) } ?? LetterHistory()
        due = history.letter(at: now())
    }

    func wentAway() { left = now() }

    /// Says whether this is a new visit.
    @discardableResult
    func cameBack() -> Bool {
        guard let left else { return false }
        self.left = nil
        guard now().timeIntervalSince(left) >= Self.newVisit else { return false }
        due = history.letter(at: now())
        return true
    }

    /// He gave a photo a Yes or No.
    func sorted() {
        guard defaults != nil else { return }
        begin()
        let date = now()
        if let counted, date >= counted.start, date < counted.end { return }
        counted = calendar.dateInterval(of: .day, for: date)
        if history.sorted(at: date, calendar: calendar) { save() }
    }

    /// He is on his way to his photos, so not in this visit.
    func postpone() { begin(); if due != nil { due = nil } }

    func showed() {
        begin()
        due = nil
        counted = nil
        history.showed(at: now())
        save()
    }

    /// He tipped, or chose Don’t Ask Again.
    func end() {
        begin()
        due = nil
        guard !history.isOver else { return }
        history.isOver = true
        save()
    }

    private func save() {
        guard let defaults, let data = try? JSONEncoder().encode(history) else { return }
        defaults.set(data, forKey: Self.key)
    }
}
