import Foundation

/// The Export sheet's XMP switch: on when packets exist, until it is changed by hand.
struct ExportXMPInclusionChoice: Equatable, Sendable {
    private(set) var isIncluded = false
    private(set) var wasManuallySet = false

    mutating func applyRecognizedPacketCount(_ count: Int) {
        guard !wasManuallySet else { return }
        isIncluded = count > 0
    }

    mutating func setManually(_ value: Bool) {
        isIncluded = value
        wasManuallySet = true
    }
}

struct XMPExportSourceInspection: Equatable, Sendable {
    let recognizedPacketCount: Int
    let excludedACRCompanionCount: Int
}
