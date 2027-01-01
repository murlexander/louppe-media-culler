import SwiftUI

/// The Filter facets with a typed lower and upper limit. They differ only in
/// what is here: the filter's fields, the text format and the labels.
enum FilterNumericRange: CaseIterable {
    case aperture, shutter, iso, duration, videoFrameRate

    enum Bound { case from, to }

    struct Field: Hashable {
        let range: FilterNumericRange
        let bound: Bound
    }

    var from: Field { Field(range: self, bound: .from) }
    var to: Field { Field(range: self, bound: .to) }

    struct FilterFields {
        let from: WritableKeyPath<PhotoFilter, Double>
        let to: WritableKeyPath<PhotoFilter, Double>
        let isEnabled: WritableKeyPath<PhotoFilter, Bool>
    }

    var fields: FilterFields {
        switch self {
        case .aperture: FilterFields(from: \.apertureFrom, to: \.apertureTo, isEnabled: \.apertureEnabled)
        case .shutter: FilterFields(from: \.shutterFrom, to: \.shutterTo, isEnabled: \.shutterEnabled)
        case .iso: FilterFields(from: \.isoFrom, to: \.isoTo, isEnabled: \.isoEnabled)
        case .duration: FilterFields(from: \.durationFrom, to: \.durationTo, isEnabled: \.durationEnabled)
        case .videoFrameRate:
            FilterFields(from: \.videoFrameRateFrom, to: \.videoFrameRateTo, isEnabled: \.videoFrameRateEnabled)
        }
    }

    /// The limits of the open folder, or nil when no item has the value.
    @MainActor
    func available(in store: SessionStore) -> ClosedRange<Double>? {
        switch self {
        case .aperture: store.apertureRange
        case .shutter: store.shutterRange
        case .iso: store.isoRange
        case .duration: store.durationRange
        case .videoFrameRate: store.videoFrameRateRange
        }
    }

    // MARK: - Labels

    /// Nil where the section's own title says it.
    var title: String? {
        switch self {
        case .aperture: L10n.text("Aperture")
        case .shutter: L10n.text("Shutter speed")
        case .iso: "ISO"
        case .duration: nil
        case .videoFrameRate: L10n.text("Frame rate")
        }
    }

    var fieldWidth: CGFloat {
        switch self {
        case .aperture: 52
        case .shutter: 72
        case .iso: 68
        case .duration: 76
        case .videoFrameRate: 62
        }
    }

    func accessibilityLabel(of bound: Bound) -> String {
        switch (self, bound) {
        case (.aperture, .from): L10n.text("Minimum aperture")
        case (.aperture, .to): L10n.text("Maximum aperture")
        case (.shutter, .from): L10n.text("Minimum shutter speed")
        case (.shutter, .to): L10n.text("Maximum shutter speed")
        case (.iso, .from): L10n.text("Minimum ISO")
        case (.iso, .to): L10n.text("Maximum ISO")
        case (.duration, .from): L10n.text("Minimum media duration")
        case (.duration, .to): L10n.text("Maximum media duration")
        case (.videoFrameRate, .from): L10n.text("Minimum video frame rate")
        case (.videoFrameRate, .to): L10n.text("Maximum video frame rate")
        }
    }

    // MARK: - Text

    func format(_ value: Double) -> String {
        switch self {
        case .aperture: MetadataFormat.decimal(value)
        case .shutter: MetadataFormat.shutter(value)
        case .iso: MetadataFormat.iso(value)
        case .duration: MediaDurationFormat.display(value)
        case .videoFrameRate: VideoMetadataFormat.frameRate(value).replacingOccurrences(of: " fps", with: "")
        }
    }

    func parse(_ text: String) -> Double? {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: ",", with: ".")
            .lowercased()
        switch self {
        case .aperture:
            if text.hasPrefix("f/") { text.removeFirst(2) }
            guard let number = Double(text), number.isFinite, number > 0 else { return nil }
            return number
        case .shutter:
            if text.hasSuffix("s") { text.removeLast() }
            return Self.shutterSeconds(text)
        case .iso:
            guard let number = Double(text), number.isFinite, number > 0, number.rounded() == number else { return nil }
            return number
        case .duration:
            if text.hasSuffix("s") { text.removeLast() }
            return Self.durationSeconds(text)
        case .videoFrameRate:
            guard let value = Double(text), MediaNumeric.frameRate(value) != nil else { return nil }
            return value
        }
    }

    /// Display formatting rounds some legal EXIF values. If the user-entered
    /// value equals what a folder bound displays, retain the exact bound so a
    /// neutral full range cannot accidentally exclude its edge photo.
    func snap(_ value: Double, toDisplayedBound bound: Double) -> Double {
        parse(format(bound)) == value ? bound : value
    }

    private static func shutterSeconds(_ text: String) -> Double? {
        let components = text.split(separator: "/", omittingEmptySubsequences: false)
        let seconds: Double?
        if components.count == 2,
           let numerator = Double(components[0]),
           let denominator = Double(components[1]),
           denominator != 0 {
            seconds = numerator / denominator
        } else if components.count == 1 {
            seconds = Double(text)
        } else {
            seconds = nil
        }
        guard let seconds, seconds.isFinite, seconds > 0 else { return nil }
        return seconds
    }

    private static func durationSeconds(_ text: String) -> Double? {
        let fields = text.split(separator: ":", omittingEmptySubsequences: false)
        let seconds: Double?
        switch fields.count {
        case 1:
            seconds = Double(fields[0])
        case 2:
            if let minutes = Double(fields[0]), minutes >= 0,
               let remainder = Double(fields[1]), remainder >= 0, remainder < 60 {
                seconds = minutes * 60 + remainder
            } else {
                seconds = nil
            }
        case 3:
            if let hours = Double(fields[0]), hours >= 0,
               let minutes = Double(fields[1]), minutes >= 0, minutes < 60,
               let remainder = Double(fields[2]), remainder >= 0, remainder < 60 {
                seconds = hours * 3600 + minutes * 60 + remainder
            } else {
                seconds = nil
            }
        default:
            seconds = nil
        }
        guard let seconds, seconds.isFinite, seconds >= 0 else { return nil }
        return seconds
    }
}

/// Only explicitly edited endpoints are parsed from their rounded display.
/// Untouched endpoints keep the exact filter value; opening/closing is a no-op.
enum NumericFilterRangeDraft {
    static func resolve(
        available: ClosedRange<Double>,
        currentFrom: Double, currentTo: Double, isEnabled: Bool,
        fromText: String, toText: String,
        editedFrom: Bool, editedTo: Bool,
        parse: (String) -> Double?,
        snap: (Double, Double) -> Double
    ) -> (from: Double, to: Double)? {
        guard editedFrom || editedTo else { return nil }
        let from: Double
        let to: Double
        if editedFrom {
            guard let parsed = parse(fromText) else { return nil }
            from = snap(parsed, available.lowerBound)
        } else {
            from = isEnabled ? currentFrom : available.lowerBound
        }
        if editedTo {
            guard let parsed = parse(toText) else { return nil }
            to = snap(parsed, available.upperBound)
        } else {
            to = isEnabled ? currentTo : available.upperBound
        }
        guard from.isFinite, to.isFinite, from <= to else { return nil }
        return (from, to)
    }
}
