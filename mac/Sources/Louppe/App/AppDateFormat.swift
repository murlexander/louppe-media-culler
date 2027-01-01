import Foundation

/// How every date and time in the app is shown; no call site builds its own
/// display DateFormatter.
///
/// It follows the Mac's settings, including the custom "Date format" picker in
/// Language & Region. Only style-based formatters honor that one:
/// `setLocalizedDateFormatFromTemplate` ignores it, so the formatters below are
/// set through `dateStyle`/`timeStyle`, never with templates or patterns.
enum AppDateFormat {
    /// e.g. "2026.07.11"
    static func day(_ date: Date) -> String {
        dayFormatter.string(from: date)
    }

    /// e.g. "2026.07.11, 2:32 PM" (12/24-hour clock per system setting)
    static func dayAndTime(_ date: Date) -> String {
        dayAndTimeFormatter.string(from: date)
    }

    /// e.g. "2023.03.28 – 2026.07.11". Composed from two `day` strings so
    /// both ends always render the full, identical pattern.
    static func dayRange(from start: Date, to end: Date) -> String {
        "\(day(start)) – \(day(end))"
    }

    /// Organize's shorter folder labels. They take their order, widths and
    /// separator from the day style instead of imposing yyyy-MM.
    static func yearAndMonth(_ date: Date) -> String {
        yearAndMonthFormatter.string(from: date)
    }

    static func year(_ date: Date) -> String {
        yearFormatter.string(from: date)
    }

    /// A whole year for the filter's year list, e.g. "2024", in the calendar
    /// that produced `CaptureYear`. Unlike `year(Date)`, this never inherits a
    /// short style's two-digit year.
    static func year(_ year: CaptureYear) -> String {
        format(year, with: fullYearFormatter)
    }

    static func year(_ year: CaptureYear, calendar: Calendar, locale: Locale) -> String {
        format(year, with: makeFullYearFormatter(calendar: calendar, locale: locale))
    }

    private static func format(_ year: CaptureYear, with formatter: DateFormatter) -> String {
        guard let calendar = formatter.calendar,
              let date = year.representativeDate(in: calendar) else { return String(year.year) }
        return formatter.string(from: date)
    }

    /// Built once per launch. The user's locale, not the POSIX one that EXIF
    /// parsing needs.
    private static func makeFormatter(
        dateStyle: DateFormatter.Style,
        timeStyle: DateFormatter.Style
    ) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = .current
        formatter.dateStyle = dateStyle
        formatter.timeStyle = timeStyle
        return formatter
    }

    private static let dayFormatter = makeFormatter(dateStyle: .short, timeStyle: .none)
    private static let dayAndTimeFormatter = makeFormatter(dateStyle: .short, timeStyle: .short)

    private static let yearAndMonthFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = .current
        formatter.calendar = dayFormatter.calendar
        formatter.timeZone = dayFormatter.timeZone
        formatter.dateFormat = yearAndMonthPattern(from: dayFormatter.dateFormat)
        return formatter
    }()

    private static let yearFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = .current
        formatter.calendar = dayFormatter.calendar
        formatter.timeZone = dayFormatter.timeZone
        formatter.dateFormat = yearField(in: dayFormatter.dateFormat) ?? "y"
        return formatter
    }()

    /// Matches `PhotoFile.captureYear`, which uses `Calendar.current`.
    private static let fullYearFormatter = makeFullYearFormatter(calendar: .current, locale: .current)

    /// "y" is the unpadded full year in the calendar's digits. Japanese era
    /// years repeat (Heisei 6, Reiwa 6), so that calendar also shows the era.
    private static func makeFullYearFormatter(calendar: Calendar, locale: Locale) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        switch calendar.identifier {
        case .japanese:
            formatter.dateFormat = DateFormatter.dateFormat(fromTemplate: "Gy", options: 0, locale: locale) ?? "G y"
        case let id where isCyclic(id):
            // Cyclic years repeat every 60 years; "r" (related Gregorian
            // year) keeps them distinct, e.g. "1964(jia-chen)".
            var components = Locale.Components(locale: locale)
            components.calendar = calendar.identifier
            let pattern = DateFormatter.dateFormat(
                fromTemplate: "rU", options: 0, locale: Locale(components: components)) ?? "r(U)"
            formatter.dateFormat = pattern.contains("r") ? pattern : "r " + pattern
        default:
            formatter.dateFormat = "y"
        }
        return formatter
    }

    private static func isCyclic(_ identifier: Calendar.Identifier) -> Bool {
        if identifier == .chinese { return true }
        if #available(macOS 26.0, *) { return identifier == .dangi }
        return false
    }

    /// Keeps the day pattern's year and month spelling and punctuation.
    private static func yearAndMonthPattern(from pattern: String) -> String {
        let fields = dateFields(in: pattern)
        guard let year = fields.first(where: { "yYuUr".contains($0.symbol) }),
              let month = fields.first(where: { "ML".contains($0.symbol) }) else {
            return "y-MM"
        }
        let ordered = [year, month].sorted {
            $0.range.lowerBound < $1.range.lowerBound
        }
        return String(pattern[ordered[0].range])
            + separator(in: pattern, fields: fields, from: ordered[0], to: ordered[1])
            + String(pattern[ordered[1].range])
    }

    private static func yearField(in pattern: String) -> String? {
        dateFields(in: pattern)
            .first(where: { "yYuUr".contains($0.symbol) })
            .map { String(pattern[$0.range]) }
    }

    private struct PatternField {
        let symbol: Character
        let range: Range<String.Index>
    }

    private static func dateFields(in pattern: String) -> [PatternField] {
        var result: [PatternField] = []
        var index = pattern.startIndex
        var quoted = false
        while index < pattern.endIndex {
            let character = pattern[index]
            if character == "'" {
                let next = pattern.index(after: index)
                if next < pattern.endIndex, pattern[next] == "'" {
                    index = pattern.index(after: next)
                    continue
                }
                quoted.toggle()
                index = next
                continue
            }
            guard !quoted, character.isLetter else {
                index = pattern.index(after: index)
                continue
            }
            let start = index
            index = pattern.index(after: index)
            while index < pattern.endIndex, pattern[index] == character {
                index = pattern.index(after: index)
            }
            result.append(PatternField(
                symbol: character,
                range: start..<index
            ))
        }
        return result
    }

    /// The first punctuation between two of the pattern's fields.
    private static func separator(
        in pattern: String, fields: [PatternField], from first: PatternField, to last: PatternField
    ) -> String {
        let between = fields.filter {
            $0.range.lowerBound >= first.range.lowerBound && $0.range.lowerBound <= last.range.lowerBound
        }
        return zip(between, between.dropFirst())
            .map { String(pattern[$0.range.upperBound..<$1.range.lowerBound]) }
            .first { !$0.isEmpty } ?? "."
    }
}
