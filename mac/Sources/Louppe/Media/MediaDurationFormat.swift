import Foundation

enum MediaDurationFormat {
    static func display(_ seconds: TimeInterval?) -> String {
        guard let rounded = MediaNumeric.roundedNonnegativeInt(seconds)
        else { return "--:--" }
        let hours = rounded / 3600
        let minutes = (rounded % 3600) / 60
        let remaining = rounded % 60
        if hours > 0 {
            return "\(hours):"
                + String(format: "%02d:%02d", minutes, remaining)
        }
        return String(format: "%d:%02d", minutes, remaining)
    }

    static func accessibility(_ seconds: TimeInterval?) -> String {
        guard let rounded = MediaNumeric.roundedNonnegativeInt(seconds)
        else { return L10n.text("Unknown duration") }
        let hours = rounded / 3600
        let minutes = (rounded % 3600) / 60
        let remaining = rounded % 60
        var parts: [String] = []
        if hours > 0 { parts.append(L10n.plural("%lld hours", hours)) }
        if minutes > 0 { parts.append(L10n.plural("%lld minutes", minutes)) }
        if remaining > 0 || parts.isEmpty { parts.append(L10n.plural("%lld seconds", remaining)) }
        return parts.joined(separator: ", ")
    }
}
