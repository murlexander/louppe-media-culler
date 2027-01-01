import Darwin
import Foundation

extension ExportWorker {
    enum CopyFailurePhase {
        case planning
        case readingSource
        case publishingDestination
        case safetyRecord
    }

    enum MoveFailurePhase {
        case staging
        case publishing
        case safetyRecord
    }

    static func moveFailureMessage(
        for error: Error,
        phase: MoveFailurePhase,
        filename: String
    ) -> String {
        let chain = errorChain(error)
        let posixCodes = Set(chain.compactMap { candidate -> Int? in
            candidate.domain == NSPOSIXErrorDomain ? candidate.code : nil
        })
        if posixCodes.contains(Int(EEXIST)) {
            return L10n.text("The destination for \(filename) was claimed after confirmation. Louppe stopped without overwriting it.")
        }
        if !posixCodes.isDisjoint(with: [Int(ENOTSUP), Int(EOPNOTSUPP)]) {
            return L10n.text("This storage does not support the collision-safe rename needed to move \(filename).")
        }
        if posixCodes.contains(Int(ENOSPC)) {
            return L10n.text("The storage ran out of free space while moving \(filename).")
        }
        if !posixCodes.isDisjoint(with: [Int(EACCES), Int(EPERM), Int(EROFS)]) {
            return L10n.text("The storage stopped allowing changes while Louppe was moving \(filename).")
        }
        switch phase {
        case .staging:
            return L10n.text("Louppe could not safely begin moving \(filename): \(error.localizedDescription)")
        case .publishing:
            return L10n.text("Louppe could not place \(filename) at its confirmed destination: \(error.localizedDescription)")
        case .safetyRecord:
            return L10n.text("Louppe could not update the file-safety record for \(filename): \(error.localizedDescription)")
        }
    }

    static func copyFailureMessage(
        for error: Error,
        phase: CopyFailurePhase
    ) -> String {
        if let error = error as? CameraError { return error.localizedDescription }
        if isUnavailableSourceError(error) {
            return L10n.text("The source drive disconnected and did not remount in time")
        }
        let chain = errorChain(error)
        if chain.contains(where: {
            $0.domain == NSPOSIXErrorDomain && $0.code == Int(ENOSPC)
        }) || chain.contains(where: {
            $0.domain == NSCocoaErrorDomain
                && $0.code == NSFileWriteOutOfSpaceError
        }) {
            return L10n.text("The destination ran out of free space")
        }
        if chain.contains(where: {
            $0.domain == NSPOSIXErrorDomain
                && [Int(EACCES), Int(EPERM), Int(EROFS)].contains($0.code)
        }) {
            return phase == .readingSource
                ? L10n.text("The source file could no longer be read")
                : L10n.text("The destination could no longer be written")
        }
        switch phase {
        case .planning:
            return L10n.text("Louppe could not create a safe export plan: \(error.localizedDescription)")
        case .readingSource:
            return L10n.text("A source file could not be copied: \(error.localizedDescription)")
        case .publishingDestination:
            return L10n.text("A completed copy could not be published at the destination: \(error.localizedDescription)")
        case .safetyRecord:
            return L10n.text("Louppe could not advance its durable file-safety record: \(error.localizedDescription)")
        }
    }

    enum ExportWorkerError: Error {
        case missingTouchedIdentity
        case copiedFileChanged
        case couldNotReserveRetirementPath
    }
}
