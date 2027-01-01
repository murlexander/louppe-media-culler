import Foundation

/// What recovery did for an interrupted Copy or Move, once it finished.
enum ExportRecoveryDisposition: Equatable, Sendable {
    /// Every file is accounted for.
    case finished
    /// Some files are left as they are for the photographer to check.
    case needsAttention
}

extension ExportManager.Outcome {
    func resolvingRecovery(_ disposition: ExportRecoveryDisposition?) -> Self {
        guard recoveryRequired, let disposition else { return self }
        var outcome = self
        outcome.recoveryDisposition = disposition
        return outcome
    }

    var resultTitle: String {
        // The result sheet opens on a recovered result only once recovery
        // has finished (`SessionStore.presentPendingExportResult`).
        if recoveryRequired {
            if recoveryDisposition == .needsAttention { return L10n.text("Files need attention") }
            return mode == .copy ? L10n.text("Copy interrupted") : L10n.text("Move interrupted")
        }
        if cancelled { return L10n.text("Copy stopped") }
        return isClean ? L10n.text("Export complete") : L10n.text("Export finished with problems")
    }

    /// The result sheet's spoken summary below its heading.
    var sheetSummary: String { SpokenSummary.belowHeading(resultMessage) }

    var resultMessage: String {
        if recoveryRequired {
            let cause = failureMessage.map {
                $0.hasSuffix(".") ? "\($0) " : "\($0). "
            } ?? ""
            if recoveryDisposition == .needsAttention {
                return cause
                    + L10n.text("Some files still need attention. Check the destination and the source folder before another file operation.")
            }
            return cause + (mode == .copy
                ? L10n.text("Recovery finished. Verified completed copies stay at the destination; unfinished copies were removed.")
                : L10n.text("Recovery finished. Completed groups stay at the destination; incomplete groups returned to the source."))
        }
        let count = files
        // Count first, like Rename's "2 files renamed": a clean result is
        // this one phrase; problems follow as sentences.
        var text: String
        if destinations.count > 1 {
            text = mode == .copy
                ? L10n.plural("%lld files copied to %lld folders", counts: [count, destinations.count])
                : L10n.plural("%lld files moved to %lld folders", counts: [count, destinations.count])
        } else {
            let folder = destination.lastPathComponent
            text = mode == .copy
                ? L10n.plural("%lld files copied to %@", count, arguments: [folder])
                : L10n.plural("%lld files moved to %@", count, arguments: [folder])
        }
        // A sentence that follows the bare phrase needs its full stop first.
        var phraseOpen = true
        func appendSentence(_ sentence: String) {
            if phraseOpen { text += "." }
            phraseOpen = false
            text += sentence
        }
        switch mode {
        case .copy:
            if cancelled {
                text += L10n.text(". Completed photos stay at the destination; the photo in progress rolled back.")
                phraseOpen = false
                if let reason = cancellationReason {
                    text += " \(reason.userMessage)"
                } else {
                    text += L10n.text(" The stop reason is missing. Send the diagnostic log with this report.")
                }
            } else if failedPhotos > 0 {
                text += L10n.plural(" — %lld items couldn't be copied and rolled back.", failedPhotos)
                phraseOpen = false
            }
            if inconsistentPhotos > 0 {
                appendSentence(L10n.text(" For \(L10n.number(inconsistentPhotos)), rollback also failed; check the destination for a partial pair."))
            }
        case .move:
            if failedPhotos > 0 {
                text += L10n.plural(" — %lld items couldn't be moved and stayed in the session.", failedPhotos)
                phraseOpen = false
            }
            if inconsistentPhotos > 0 {
                appendSentence(L10n.text(" For \(L10n.number(inconsistentPhotos)), rollback also failed; check both the source folder and the destination."))
            }
        case .metadataXMP:
            break
        }
        if journalFailure {
            appendSentence(L10n.text(" Safety checks stopped the operation before the next file. Affected originals remain at their last verified location."))
        }
        if let failure = failureMessage {
            appendSentence(failure.hasSuffix(".") ? " \(failure)" : " \(failure).")
        }
        return text
    }
}

extension ExportManager.Outcome {
    /// Show in Finder, or Show First Folder for a routed Copy.
    var revealTitle: String {
        destinations.count > 1 ? L10n.text("Show First Folder") : L10n.text("Show in Finder")
    }
}
