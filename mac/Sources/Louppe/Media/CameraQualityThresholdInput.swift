import Foundation

/// Strict, locale-aware input shared by Settings and its validation tests.
/// A draft never changes the stored threshold until an explicit commit.
enum CameraQualityThresholdInput: Sendable {
    case highISO
    case slowShutter
    case clipping

    var range: ClosedRange<Double> {
        switch self {
        case .highISO: return 100...1_000_000
        case .slowShutter: return (1.0 / 8_000.0)...60
        case .clipping: return 0.1...100
        }
    }

    var accessibilityLabel: String {
        switch self {
        case .highISO: return L10n.text("High ISO threshold")
        case .slowShutter: return L10n.text("Slow shutter threshold in seconds")
        case .clipping: return L10n.text("Clipping threshold in percent")
        }
    }

    var inputHelp: String {
        switch self {
        case .highISO: return L10n.text("ISO 100–1,000,000. Press Return to apply.")
        case .slowShutter: return L10n.text("1/8000–60 seconds. Enter a fraction such as 1/30 or seconds such as 2.5. Press Return to apply.")
        case .clipping: return L10n.text("0.1–100%. Press Return to apply.")
        }
    }

    func validValue(_ value: Double) -> Double? {
        value.isFinite && range.contains(value) ? value : nil
    }

    func parse(_ text: String, locale: Locale = .current) -> Double? {
        let parts = text.split(separator: "/", omittingEmptySubsequences: false)
        let value: Double
        if self == .slowShutter, parts.count == 2 {
            guard let numerator = number(String(parts[0]), locale: locale),
                  let denominator = number(String(parts[1]), locale: locale),
                  denominator > 0 else { return nil }
            value = numerator / denominator
        } else {
            guard parts.count == 1, let parsed = number(text, locale: locale)
            else { return nil }
            value = parsed
        }
        return validValue(value)
    }

    /// Invalid or incomplete edits revert to the exact prior threshold.
    func committedValue(for text: String, previous: Double, locale: Locale = .current) -> Double {
        parse(text, locale: locale) ?? previous
    }

    func format(_ value: Double, locale: Locale = .current) -> String {
        if self == .slowShutter, value > 0, value < 1 {
            let reciprocal = 1 / value
            let denominator = (reciprocal * 1_000).rounded() / 1_000
            // Use a readable fraction only when parsing it returns the exact
            // same Double; nearby custom thresholds must never be rounded.
            if denominator.isFinite, denominator >= 1, 1 / denominator == value {
                return "1/\(decimalText(denominator, locale: locale))"
            }
        }
        return decimalText(value, locale: locale)
    }

    private func decimalText(_ value: Double, locale: Locale) -> String {
        // Double's lossless decimal description avoids NumberFormatter's
        // default precision limit. All supported thresholds fit plain decimal.
        var text = String(value)
        if text.hasSuffix(".0") { text.removeLast(2) }
        return text.replacingOccurrences(of: ".", with: locale.decimalSeparator ?? ".")
    }

    private func number(_ text: String, locale: Locale) -> Double? {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        let decimal = locale.decimalSeparator ?? "."
        let grouping = locale.groupingSeparator ?? ","
        // Accept grouped ISO values only when every group is complete. A
        // partially typed 6,40 must not silently become a stored ISO 640.
        if self == .highISO, grouping != decimal, value.contains(grouping) {
            let pieces = value.components(separatedBy: decimal)
            let groups = pieces[0].components(separatedBy: grouping)
            if groups.count > 1, (1...3).contains(groups[0].count),
               groups.allSatisfy({ !$0.isEmpty && $0.allSatisfy(Self.isDigit) }),
               groups.dropFirst().allSatisfy({ $0.count == 3 }) {
                value = groups.joined()
                    + (pieces.count > 1 ? decimal + pieces.dropFirst().joined(separator: decimal) : "")
            } else if grouping != "." || decimal == "." || value.contains(decimal) {
                return nil
            }
        }
        if decimal != "." {
            // A period is also accepted as a decimal separator, but never
            // combine two different decimal separators in one number.
            if value.contains(decimal), value.contains(".") { return nil }
            value = value.replacingOccurrences(of: decimal, with: ".")
        }
        guard value.allSatisfy({ Self.isDigit($0) || $0 == "." }),
              value.filter({ $0 == "." }).count <= 1,
              let result = Double(value), result.isFinite else { return nil }
        return result
    }

    private static func isDigit(_ character: Character) -> Bool {
        character >= "0" && character <= "9"
    }
}
