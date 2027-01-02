import Foundation

/// The Settings field accepts seconds in the current locale, without rounding.
enum CaptureBurstIntervalInput {
    static let range = 0.5...10.0

    static func parse(_ text: String, locale: Locale = .current) -> Double? {
        let normalized = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: locale.decimalSeparator ?? ".", with: ".")
        guard !normalized.isEmpty,
              normalized.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == ".") }),
              let value = Double(normalized), value.isFinite, range.contains(value)
        else { return nil }
        return value
    }

    static func format(_ value: Double, locale: Locale = .current) -> String {
        var text = String(value)
        if text.hasSuffix(".0") { text.removeLast(2) }
        return text.replacingOccurrences(of: ".", with: locale.decimalSeparator ?? ".")
    }
}
