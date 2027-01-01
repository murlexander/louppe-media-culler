import Foundation

/// A month of the calendar, with the days in it that have photos.
struct Month: Identifiable, Equatable, Sendable {
    struct Day: Equatable, Sendable {
        /// Its first moment.
        let start: Date
        /// Its place in the month, from 1.
        let number: Int
        /// Without screenshots, which the grid hides.
        let count: Int
        /// The photo whose picture stands for the day.
        let cover: String
    }

    /// Its first moment.
    let id: Date
    /// The places before its first day in the first week.
    let lead: Int
    let length: Int
    let days: [Day]

    var weeks: Int { (lead + length + 6) / 7 }

    /// The months that have photos, the newest last. The photos stand by date. Days are those of the device's own
    /// clock, as in `LouppeModel.source(from:to:)`, so that a day opens with what it shows.
    static func all(of photos: [Photo], in calendar: Calendar) -> [Month] {
        // A photo without a date has no day.
        var months: [Month] = [], next = photos.firstIndex { $0.date > .distantPast } ?? photos.count
        while next < photos.count {
            guard let month = calendar.dateInterval(of: .month, for: photos[next].date), let length = calendar.range(of: .day, in: .month, for: month.start)?.count else { next += 1; continue }
            // The calendar takes microseconds for each question, and is asked about single days only where the clocks change.
            let isEven = month.duration == Double(length) * 86400
            var days: [Day] = [], start = month.start
            for number in 1...length where next < photos.count {
                let end = number == length ? month.end : isEven ? start + 86400 : calendar.date(byAdding: .day, value: number, to: month.start) ?? start + 86400
                let first = next
                var count = 0
                while next < photos.count, photos[next].date < end { if !photos[next].isScreenshot { count += 1 }; next += 1 }
                if count > 0 {
                    // From its middle, as for a trip: first frames are often of a departure hall.
                    var middle = first, left = count / 2
                    while photos[middle].isScreenshot || left > 0 { if !photos[middle].isScreenshot { left -= 1 }; middle += 1 }
                    days.append(Day(start: start, number: number, count: count, cover: photos[middle].id))
                }
                start = end
            }
            guard !days.isEmpty else { continue }
            months.append(Month(id: month.start, lead: (calendar.component(.weekday, from: month.start) - calendar.firstWeekday + 7) % 7, length: length, days: days))
        }
        return months
    }
}
