import Foundation

enum ViewMode: String, CaseIterable, Sendable {
    case gallery
    case grid
    case map

    /// Views a folder can start in. The map shows part of a folder and needs
    /// Apple's map, so it is always the photographer's own step.
    static let startingViews: [ViewMode] = [.gallery, .grid]

    /// Grid shows every thumbnail itself; the others keep the Browser beside them.
    var hasBrowser: Bool { self != .grid }
}

enum AppPhase {
    case welcome
    case scanning(found: Int)
    case ready
}

enum ZoomMode {
    case fit      // fill the pane
    case actual   // 100%, scrollable
    case small    // phone-sized preview
}

enum DuplicateBurstAnalysisState: Equatable, Sendable {
    case idle
    case analyzing
    case ready
}

/// One source of truth for filesystem operations that must not overlap or be
/// interrupted by Quit, folder replacement, or updater installation.
enum FileOperationKind: Equatable, Sendable {
    case cleanUp
    case exportCopy
    case exportMove
    case organizeSource
    case renameSource
    case photosOrganization
    case photosDeletion
}

enum SessionEmptyReason: Equatable, Sendable {
    case trashedUndoable
    case deletedFromPhotos
    case movedOut
    case unavailableAfterFailedRestore
}

enum XMPPublicationLifecycleState: Equatable, Sendable {
    case idle
    case preflighting(done: Int, total: Int)
    case awaitingConfirmation(XMPPublicationPlan)
    case publishing(done: Int, total: Int)
    case cancelling
    case finished(XMPPublicationResult)
    case failed(String)
}

enum XMPConflictResolutionChoice: String, Equatable, Hashable, Sendable {
    case skip
    case useRAW
    case useJPEG
}

struct XMPConflictResolutionRequest: Equatable, Sendable {
    let conflict: XMPSameStemConflictDescriptor
    let choice: XMPConflictResolutionChoice
}

struct XMPConflictResolutionOutcome: Equatable, Sendable {
    let appliedConflictIDs: [String]
    let staleConflictIDs: [String]
    let ineligibleConflictIDs: [String]

    var appliedCount: Int { appliedConflictIDs.count }
}
