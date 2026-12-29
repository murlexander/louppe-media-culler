import Foundation

/// Sheet-local conditional default. A fresh value represents a newly opened
/// Export sheet; once the photographer changes it, later scope probes no
/// longer override that choice.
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
