import Foundation

/// One spoken form for a result, joined as VoiceOver reads a list. A status
/// panel announces its title with the detail (`announcement`). A result
/// sheet's heading already reads its title, so the summary VoiceOver lands
/// on below it starts after the title (`belowHeading`).
enum SpokenSummary {
    static func announcement(title: String, _ parts: String?...) -> String {
        join([title] + parts)
    }

    static func belowHeading(_ parts: String?...) -> String {
        join(parts)
    }

    private static func join(_ parts: [String?]) -> String {
        parts.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
    }
}

/// What recovery did for an interrupted Copy or Move, once it finished.
enum ExportRecoveryDisposition: Equatable, Sendable {
    /// Every file is accounted for.
    case finished
    /// Some files are left as they are for the photographer to check.
    case needsAttention
}

extension ExportManager.Outcome {
    /// The same result, once recovery has finished.
    func resolvingRecovery(_ disposition: ExportRecoveryDisposition?) -> Self {
        guard recoveryRequired, let disposition else { return self }
        var outcome = self
        outcome.recoveryDisposition = disposition
        return outcome
    }

    /// The result's headline, shared by the Export sheet and the completion panel.
    var resultTitle: String {
        if recoveryRequired {
            if recoveryDisposition == .needsAttention { return L10n.text("Files need attention") }
            return mode == .copy ? L10n.text("Copy interrupted") : L10n.text("Move interrupted")
        }
        if cancelled { return L10n.text("Copy stopped") }
        return isClean ? L10n.text("Export complete") : L10n.text("Export finished with problems")
    }

    /// The result sheet's spoken summary below its heading.
    var sheetSummary: String { SpokenSummary.belowHeading(resultMessage) }

    /// The result's detail: counts, destination and any problem.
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

/// A clean Copy or Move result, shown as a floating status panel after the
/// Export sheet closes. Results with problems or XMP counts stay in the sheet,
/// which has room for them.
struct ExportCompletionNotice: Equatable, Identifiable {
    let id = UUID()
    let title: String
    let detail: String
    /// The folder Show in Finder reveals: the first one for a routed Copy.
    let revealURL: URL
    let revealTitle: String

    init?(outcome: ExportManager.Outcome) {
        guard outcome.isClean, outcome.xmpSummary == nil,
              outcome.mode == .copy || outcome.mode == .move else { return nil }
        title = outcome.resultTitle
        detail = outcome.resultMessage
        revealURL = outcome.destination
        revealTitle = outcome.revealTitle
    }

    /// Spoken once when the panel appears.
    var announcement: String { SpokenSummary.announcement(title: title, detail) }
}

extension ExportManager.Outcome {
    /// Show in Finder, or Show First Folder for a routed Copy.
    var revealTitle: String {
        destinations.count > 1 ? L10n.text("Show First Folder") : L10n.text("Show in Finder")
    }
}
