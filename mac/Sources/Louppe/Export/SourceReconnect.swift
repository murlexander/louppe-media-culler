import Darwin
import Foundation

extension ExportWorker {
    /// The photographer confirmed these exact names, so a taken name needs a new
    /// plan and a new confirmation.
    static func confirmedPlanTargetsRemainAvailable(
        _ plan: Plan
    ) -> Bool {
        plan.items.allSatisfy { item in
            item.files.allSatisfy { !isVisible($0.target) }
        }
    }

    /// A copy can fail as soon as a sleeping Mac wakes, several seconds before an
    /// external drive has mounted again. Retries once the exact scanned source is
    /// back, and only if the failed copy left no partial file.
    static func copySourceWithReconnectRetry(
        writer: FileOperationJournal.Writer,
        fileIndex: Int,
        source: URL,
        temporary: URL,
        isCancelled: @escaping @Sendable () -> Bool,
        fileCopier: @escaping FileCopier
    ) throws {
        do {
            try writer.requireUnchangedSource(at: fileIndex)
            try fileCopier(source, temporary)
            return
        } catch {
            guard isTransientSourceError(error),
                  !isVisible(temporary) else {
                throw error
            }
            // A missing individual file on a still-mounted volume is not a
            // remount delay (it may have been moved or replaced). Only wait
            // when the planned volume root itself disappeared. A source that
            // is still present may retry one transient read/I/O error now.
            if !isVisible(source),
               !plannedSourceVolumeIsUnavailable(
                    writer: writer,
                    fileIndex: fileIndex
               ) {
                throw error
            }
        }

        try requireSourceAfterReconnect(
            writer: writer,
            fileIndex: fileIndex,
            source: source,
            allowCancellation: true,
            isCancelled: isCancelled
        )
        do {
            try fileCopier(source, temporary)
        } catch {
            if isTransientSourceError(error) {
                throw SourceReconnectError.unavailable(error)
            }
            throw error
        }
    }

    /// Waits for at most one minute of *awake* polling. `Thread.sleep` pauses
    /// with the process during system sleep, so closing the lid for a long time
    /// does not consume the remount grace period before the Mac wakes.
    static func requireSourceAfterReconnect(
        writer: FileOperationJournal.Writer,
        fileIndex: Int,
        source: URL,
        allowCancellation: Bool,
        isCancelled: @escaping @Sendable () -> Bool
    ) throws {
        var lastError: Error?
        for attempt in 0..<240 {
            do {
                try writer.requireUnchangedSource(at: fileIndex)
                return
            } catch {
                lastError = error
                // Present but not the scanned file: a replacement.
                if isVisible(source) { throw error }
                // Missing from a mounted volume: a real change as well.
                if !plannedSourceVolumeIsUnavailable(
                    writer: writer,
                    fileIndex: fileIndex
                ) {
                    throw error
                }
            }
            if allowCancellation, isCancelled() {
                throw SourceReconnectError.cancelled
            }
            if attempt < 239 {
                Thread.sleep(forTimeInterval: 0.25)
            }
        }
        throw SourceReconnectError.unavailable(
            lastError ?? ExportWorkerError.missingTouchedIdentity
        )
    }

    private static func plannedSourceVolumeIsUnavailable(
        writer: FileOperationJournal.Writer,
        fileIndex: Int
    ) -> Bool {
        guard let identity = try? writer.plannedIdentity(at: fileIndex) else {
            return false
        }
        return !isVisible(
            URL(fileURLWithPath: identity.volumeRootPath, isDirectory: true)
        )
    }

    static func isUnavailableSourceError(_ error: Error) -> Bool {
        if case SourceReconnectError.unavailable = error { return true }
        return [CameraError.disconnected, .noAnswer].contains(error as? CameraError)
    }

    private static func isTransientSourceError(_ error: Error) -> Bool {
        if let journalError = error as? FileOperationJournal.JournalError,
           case .missingFileIdentity = journalError {
            return true
        }
        for candidate in errorChain(error) {
            if candidate.domain == NSPOSIXErrorDomain,
               [ENOENT, EIO, ENXIO, ENODEV, ESTALE, ETIMEDOUT]
                .contains(Int32(candidate.code)) {
                return true
            }
            if candidate.domain == NSCocoaErrorDomain,
               [NSFileReadUnknownError, NSFileReadNoSuchFileError]
                .contains(candidate.code) {
                return true
            }
        }
        return false
    }

    static func errorChain(_ error: Error) -> [NSError] {
        var result: [NSError] = []
        var current: NSError? = error as NSError
        var seen = Set<ObjectIdentifier>()
        while let candidate = current,
              seen.insert(ObjectIdentifier(candidate)).inserted {
            result.append(candidate)
            current = candidate.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return result
    }

    enum SourceReconnectError: Error {
        case cancelled
        case unavailable(Error)
    }
}
