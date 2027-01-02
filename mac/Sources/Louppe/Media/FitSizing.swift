import AppKit

/// When the Fit photo is asked for after a step, for the view and the session alike.
@MainActor
enum FitRequestTiming {
    nonisolated static let debounceNanoseconds: UInt64 = 40_000_000
    /// A photo change this long after the previous one is not key repeat.
    nonisolated static let isolatedStepInterval: Duration = .milliseconds(150)
    #if LOUPPE_TEST_SEAMS
    /// Stretched by tests so a busy machine cannot blur immediate and debounced requests.
    static var forTesting: (debounceNanoseconds: UInt64, isolatedStepInterval: Duration)?
    #endif
    static var current: (debounceNanoseconds: UInt64, isolatedStepInterval: Duration) {
        #if LOUPPE_TEST_SEAMS
        if let forTesting { return forTesting }
        #endif
        return (debounceNanoseconds, isolatedStepInterval)
    }
}

/// How a Fit preview that is not a RAW render is requested. Only formats
/// with a measured gain leave `.bounded`: HEIC, JPEG XL, NEF previews and
/// the rest decode no faster at native or exact scales.
enum FitDecodeSizing: Hashable, Sendable {
    /// Long edge at most 4,096 pixels.
    case bounded
    /// JPEG decoder scales sized to cover this display tier.
    case exactScale(coverage: CGSize)
    /// RAF camera previews are about 4,416 pixels; resampling them to 4,096
    /// more than doubled the decode.
    case embeddedPreview

    init(item: PhotoItem, mode: RawDisplayMode, coverage: CGSize?) {
        guard !mode.rendersRAW(for: item) else { self = .bounded; return }
        switch item.primaryURL.pathExtension.lowercased() {
        case "jpg", "jpeg":
            if let coverage, coverage.width > 0, coverage.height > 0 {
                self = .exactScale(coverage: coverage)
            } else {
                self = .bounded
            }
        case "raf": self = .embeddedPreview
        default: self = .bounded
        }
    }

    /// The size tier in full-preview cache keys.
    var keySuffix: String {
        switch self {
        case .bounded: return ""
        case .exactScale(let coverage): return "|fit-scaled-\(Int(coverage.width))x\(Int(coverage.height))"
        case .embeddedPreview: return "|fit-embedded"
        }
    }
}

extension ImagePipeline {
    // MARK: - Fit sizing

    /// Hard long-edge limit for Fit outputs that skip resampling: 12.5% over
    /// the 4,096-pixel bound, about 7 MiB more per decoded 3:2 image.
    static let fitOutputPixelBound: CGFloat = 4608

    /// Largest active display in backing pixels. No Fit viewport can show
    /// more, and window resizing never changes it, so it is the size tier.
    /// nil (no display) keeps the bounded request.
    static var displayCoverage: CGSize? { DisplayCoverage.shared.current }
    static let displayCoverageDidChange = Notification.Name("louppe.display-coverage-changed")

    private final class DisplayCoverage: @unchecked Sendable {
        static let shared = DisplayCoverage()
        private let lock = NSLock()
        private var value: CGSize?
        private var observer: NSObjectProtocol?

        private init() {
            value = Self.measure()
            observer = NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: nil
            ) { [weak self] _ in
                self?.update(Self.measure())
            }
        }

        var current: CGSize? { lock.withLock { value } }

        func update(_ newValue: CGSize?) {
            let changed = lock.withLock {
                guard value != newValue else { return false }
                value = newValue
                return true
            }
            if changed { NotificationCenter.default.post(name: ImagePipeline.displayCoverageDidChange, object: nil) }
        }

        /// CoreGraphics display modes are safe off the main thread.
        private static func measure() -> CGSize? {
            var count: UInt32 = 0
            guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return nil }
            var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
            guard CGGetActiveDisplayList(count, &displays, &count) == .success else { return nil }
            var width = 0, height = 0
            for display in displays.prefix(Int(count)) {
                guard let mode = CGDisplayCopyDisplayMode(display) else { continue }
                let rotated = Int(CGDisplayRotation(display).rounded()) % 180 == 90
                width = max(width, rotated ? mode.pixelHeight : mode.pixelWidth)
                height = max(height, rotated ? mode.pixelWidth : mode.pixelHeight)
            }
            return width > 0 && height > 0 ? CGSize(width: width, height: height) : nil
        }
    }
}
