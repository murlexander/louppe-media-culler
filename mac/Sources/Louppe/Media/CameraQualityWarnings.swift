import Foundation

/// Allocation-free cue membership, aligned with the four optional rules.
struct QualityCueMatch: OptionSet, Sendable {
    let rawValue: UInt8

    init(rawValue: UInt8) {
        self.rawValue = rawValue
    }

    static let highISO = Self(rawValue: 1 << 0)
    static let slowShutter = Self(rawValue: 1 << 1)
    static let highlightClipping = Self(rawValue: 1 << 2)
    static let shadowClipping = Self(rawValue: 1 << 3)

    init(_ kinds: Set<QualityCueKind>) {
        self = []
        for kind in kinds {
            switch kind {
            case .highISO: insert(.highISO)
            case .slowShutter: insert(.slowShutter)
            case .highlightClipping: insert(.highlightClipping)
            case .shadowClipping: insert(.shadowClipping)
            }
        }
    }
}

/// Per-app preferences for optional camera-quality cues. These live
/// in UserDefaults, deliberately separate from the folder-bound review
/// session, so changing a threshold never writes a sidecar or affects a photo.
struct CameraQualityWarningPreferences: Equatable, Sendable {
    enum Keys {
        static let isEnabled = "cameraQualityWarnings.isEnabled"
        static let isHighISOEnabled = "cameraQualityWarnings.isHighISOEnabled"
        static let isSlowShutterEnabled = "cameraQualityWarnings.isSlowShutterEnabled"
        static let isClippingEnabled = "cameraQualityWarnings.isClippingEnabled"
        static let isHighlightClippingEnabled = "cameraQualityWarnings.isHighlightClippingEnabled"
        static let isShadowClippingEnabled = "cameraQualityWarnings.isShadowClippingEnabled"
        static let highlightPercentageThreshold = "cameraQualityWarnings.highlightPercentageThreshold"
        static let shadowPercentageThreshold = "cameraQualityWarnings.shadowPercentageThreshold"
        static let highISOThreshold = "cameraQualityWarnings.highISOThreshold"
        static let slowShutterThreshold = "cameraQualityWarnings.slowShutterThreshold"
        static let clippingPercentageThreshold = "cameraQualityWarnings.clippingPercentageThreshold"
    }

    static let defaultHighISOThreshold = 6_400.0
    static let defaultSlowShutterThreshold = 1.0 / 30.0
    static let defaultClippingPercentageThreshold = 10.0

    var isEnabled: Bool
    var isHighISOEnabled: Bool
    var isSlowShutterEnabled: Bool
    var isHighlightClippingEnabled: Bool
    var isShadowClippingEnabled: Bool
    var highISOThreshold: Double
    var slowShutterThreshold: Double
    var highlightPercentageThreshold: Double
    var shadowPercentageThreshold: Double

    var needsHistogram: Bool {
        isEnabled && (isHighlightClippingEnabled || isShadowClippingEnabled)
    }

    var hasEnabledRules: Bool {
        isEnabled && (isHighISOEnabled || isSlowShutterEnabled || needsHistogram)
    }

    init(
        isEnabled: Bool = true,
        isHighISOEnabled: Bool = true,
        isSlowShutterEnabled: Bool = true,
        isHighlightClippingEnabled: Bool = true,
        isShadowClippingEnabled: Bool = true,
        highISOThreshold: Double = Self.defaultHighISOThreshold,
        slowShutterThreshold: Double = Self.defaultSlowShutterThreshold,
        highlightPercentageThreshold: Double = Self.defaultClippingPercentageThreshold,
        shadowPercentageThreshold: Double = Self.defaultClippingPercentageThreshold
    ) {
        self.isEnabled = isEnabled
        self.isHighISOEnabled = isHighISOEnabled
        self.isSlowShutterEnabled = isSlowShutterEnabled
        self.isHighlightClippingEnabled = isHighlightClippingEnabled
        self.isShadowClippingEnabled = isShadowClippingEnabled
        self.highISOThreshold = Self.validISOThreshold(highISOThreshold)
        self.slowShutterThreshold = Self.validSlowShutterThreshold(
            slowShutterThreshold
        )
        self.highlightPercentageThreshold = Self.validClippingThreshold(
            highlightPercentageThreshold
        )
        self.shadowPercentageThreshold = Self.validClippingThreshold(
            shadowPercentageThreshold
        )
    }

    static func load(from defaults: UserDefaults = .standard) -> Self {
        // One rule and one threshold covered highlights and shadows at first.
        // They seed the two rules once; later edits are never overwritten.
        for key in [Keys.isHighlightClippingEnabled, Keys.isShadowClippingEnabled]
            where defaults.object(forKey: key) == nil {
            defaults.set(isOn(Keys.isClippingEnabled, in: defaults), forKey: key)
        }
        for key in [Keys.highlightPercentageThreshold, Keys.shadowPercentageThreshold]
            where defaults.object(forKey: key) == nil {
            defaults.set(double(for: Keys.clippingPercentageThreshold, in: defaults,
                                fallback: defaultClippingPercentageThreshold), forKey: key)
        }
        return Self(
            isEnabled: isOn(Keys.isEnabled, in: defaults),
            isHighISOEnabled: isOn(Keys.isHighISOEnabled, in: defaults),
            isSlowShutterEnabled: isOn(Keys.isSlowShutterEnabled, in: defaults),
            isHighlightClippingEnabled: defaults.bool(forKey: Keys.isHighlightClippingEnabled),
            isShadowClippingEnabled: defaults.bool(forKey: Keys.isShadowClippingEnabled),
            highISOThreshold: double(for: Keys.highISOThreshold, in: defaults, fallback: defaultHighISOThreshold),
            slowShutterThreshold: double(for: Keys.slowShutterThreshold, in: defaults,
                                         fallback: defaultSlowShutterThreshold),
            highlightPercentageThreshold: defaults.double(forKey: Keys.highlightPercentageThreshold),
            shadowPercentageThreshold: defaults.double(forKey: Keys.shadowPercentageThreshold)
        )
    }

    func save(to defaults: UserDefaults = .standard) {
        defaults.set(isEnabled, forKey: Keys.isEnabled)
        defaults.set(isHighISOEnabled, forKey: Keys.isHighISOEnabled)
        defaults.set(isSlowShutterEnabled, forKey: Keys.isSlowShutterEnabled)
        defaults.set(isHighlightClippingEnabled, forKey: Keys.isHighlightClippingEnabled)
        defaults.set(isShadowClippingEnabled, forKey: Keys.isShadowClippingEnabled)
        defaults.set(highlightPercentageThreshold, forKey: Keys.highlightPercentageThreshold)
        defaults.set(shadowPercentageThreshold, forKey: Keys.shadowPercentageThreshold)
        defaults.set(highISOThreshold, forKey: Keys.highISOThreshold)
        defaults.set(slowShutterThreshold, forKey: Keys.slowShutterThreshold)
        // For versions from before the split.
        defaults.set(highlightPercentageThreshold, forKey: Keys.clippingPercentageThreshold)
    }

    /// Every rule is on until someone turns it off.
    private static func isOn(_ key: String, in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: key) == nil || defaults.bool(forKey: key)
    }

    private static func double(
        for key: String,
        in defaults: UserDefaults,
        fallback: Double
    ) -> Double {
        guard defaults.object(forKey: key) != nil else { return fallback }
        return defaults.double(forKey: key)
    }

    private static func validISOThreshold(_ value: Double) -> Double {
        guard let value = CameraQualityThresholdInput.highISO.validValue(value)
        else { return defaultHighISOThreshold }
        return value
    }

    private static func validSlowShutterThreshold(_ value: Double) -> Double {
        guard let value = CameraQualityThresholdInput.slowShutter.validValue(value)
        else { return defaultSlowShutterThreshold }
        return value
    }

    private static func validClippingThreshold(_ value: Double) -> Double {
        guard let value = CameraQualityThresholdInput.clipping.validValue(value)
        else { return defaultClippingPercentageThreshold }
        return value
    }
}

/// One non-blocking cue in the Info panel. The cue describes a review
/// condition; it never changes review metadata or makes a quality verdict.
struct CameraQualityWarning: Equatable, Identifiable, Sendable {
    typealias Kind = QualityCueKind

    let kind: Kind
    let measuredValue: Double

    var id: Kind { kind }

    var title: String { kind.title }

    var compactValue: String {
        switch kind {
        case .highISO: return "ISO \(Self.iso(measuredValue))"
        case .slowShutter: return Self.shutter(measuredValue)
        case .highlightClipping, .shadowClipping: return Self.percentage(measuredValue)
        }
    }

    /// Numeric classification shared by filters and displayed warnings. Only
    /// the displayed primary owns paired metadata and revision-bound analysis.
    static func matchingKinds(
        for item: PhotoItem,
        analysis: HistogramAnalysis?,
        preferences: CameraQualityWarningPreferences
    ) -> QualityCueMatch {
        guard preferences.isEnabled, item.mediaKind == .photo else { return [] }
        var matches: QualityCueMatch = []
        if preferences.isHighISOEnabled,
           let iso = MediaNumeric.iso(item.iso), iso >= preferences.highISOThreshold {
            matches.insert(.highISO)
        }
        if preferences.isSlowShutterEnabled,
           let shutter = MediaNumeric.shutterSpeed(item.shutterSpeed),
           shutter >= preferences.slowShutterThreshold {
            matches.insert(.slowShutter)
        }
        if let analysis {
            if preferences.isHighlightClippingEnabled,
               analysis.highlightPercentage >= preferences.highlightPercentageThreshold {
                matches.insert(.highlightClipping)
            }
            if preferences.isShadowClippingEnabled,
               analysis.shadowPercentage >= preferences.shadowPercentageThreshold {
                matches.insert(.shadowClipping)
            }
        }
        return matches
    }

    static func warnings(
        for item: PhotoItem,
        analysis: HistogramAnalysis?,
        preferences: CameraQualityWarningPreferences
    ) -> [Self] {
        let matches = matchingKinds(for: item, analysis: analysis, preferences: preferences)
        guard !matches.isEmpty else { return [] }
        var warnings: [Self] = []

        if matches.contains(.highISO), let iso = item.iso {
            warnings.append(Self(kind: .highISO, measuredValue: iso))
        }
        if matches.contains(.slowShutter), let shutter = item.shutterSpeed {
            warnings.append(Self(kind: .slowShutter, measuredValue: shutter))
        }
        if let analysis {
            if matches.contains(.highlightClipping) {
                warnings.append(Self(kind: .highlightClipping, measuredValue: analysis.highlightPercentage))
            }
            if matches.contains(.shadowClipping) {
                warnings.append(Self(kind: .shadowClipping, measuredValue: analysis.shadowPercentage))
            }
        }
        return warnings
    }

    private static func iso(_ value: Double) -> String {
        MetadataFormat.iso(value)
    }

    private static func shutter(_ value: Double) -> String {
        let formatted = MetadataFormat.shutter(value)
        return formatted.hasSuffix("s") ? formatted : "\(formatted)s"
    }

    private static func percentage(_ value: Double) -> String {
        if value == 0 { return "0%" }
        if value < 0.1 { return "<0.1%" }
        if value < 10 { return String(format: "%.1f%%", value) }
        return String(format: "%.0f%%", value)
    }
}
