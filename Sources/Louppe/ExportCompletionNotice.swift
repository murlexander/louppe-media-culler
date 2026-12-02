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
            switch recoveryDisposition {
            case .finished:
                return mode == .copy ? L10n.text("Copy interrupted") : L10n.text("Move interrupted")
            case .needsAttention:
                return L10n.text("Files need attention")
            case nil:
                return mode == .copy
                    ? L10n.text("Securing copied files")
                    : L10n.text("Securing moved files")
            }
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
            switch recoveryDisposition {
            case .finished:
                return cause + (mode == .copy
                    ? L10n.text("Recovery finished. Verified completed copies stay at the destination; unfinished copies were removed.")
                    : L10n.text("Recovery finished. Completed groups stay at the destination; incomplete groups returned to the source."))
            case .needsAttention:
                return cause
                    + L10n.text("Some files still need attention. Check the destination and the source folder before another file operation.")
            case nil:
                break
            }
            if mode == .copy {
                return cause
                    + L10n.text("Louppe recorded the interruption and keeps verified completed copies. Wait for recovery to check unfinished work before another file operation.")
            }
            return cause
                + L10n.text("Completed groups stay at the destination; incomplete groups return to the source. Wait for recovery before another file operation.")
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

/// A clean Copy or Move result, shown as a floating status panel over the
/// session after the Export sheet closes. It carries its own text and folder
/// because the sheet's ExportManager is gone by then. Problem results
/// (stopped, failed, recovery, XMP) stay in the sheet, which has room to read
/// them; so does an XMP export, whose sidecar counts don't fit a compact panel.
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

/// A clean Rename, Organize or restore result, shown in the session's status
/// panel after its sheet closes. It stays until closed: the session refresh
/// and the Undo offer follow it.
struct SourceOperationNotice: Equatable, Identifiable {
    let id = UUID()
    let kind: SourceFileChangeKind
    let outcome: SourceOrganizationOutcome
    /// The undo step this change created; nil for a restore.
    let undoRecordID: UUID?

    init?(kind: SourceFileChangeKind, outcome: SourceOrganizationOutcome, error: String?, undoRecordID: UUID? = nil) {
        guard outcome.succeeded, error == nil else { return nil }
        self.kind = kind
        self.outcome = outcome
        self.undoRecordID = outcome.wasUndo ? nil : (undoRecordID ?? outcome.undoRecordID)
    }

    var title: String { outcome.title(for: kind) }
    var detail: String { outcome.fileCountDescription(for: kind) }

    /// The ⌘Z reminder; a restore has nothing left to restore.
    var reminder: String? {
        guard !outcome.wasUndo else { return nil }
        return kind == .rename
            ? L10n.text("Restore previous filenames with ⌘Z before closing this session.")
            : L10n.text("Restore the previous layout with ⌘Z before closing this session.")
    }

    /// Undo is offered as in the result sheet: something moved, and this is
    /// not itself a restore. The store further requires this change to be
    /// the next undo step (`SessionStore.isNextUndo(of:)`).
    var offersUndo: Bool { outcome.movedFiles > 0 && !outcome.wasUndo && undoRecordID != nil }

    /// The spoken notice; the ⌘Z reminder only while its Undo is available.
    func announcement(includingReminder: Bool) -> String {
        SpokenSummary.announcement(title: title, detail, includingReminder ? reminder : nil)
    }
}

/// A clean count report (Metadata (XMP), Add to Album) in the status
/// panel: its title and one count line. Problems, stops and failures keep
/// their detailed sheet. It closes itself like Export's.
struct CountReportNotice: Equatable, Identifiable {
    let id = UUID()
    let title: String
    let detail: String

    /// Created, updated and already current, leaving out zero counts.
    init?(xmp result: XMPPublicationResult) {
        guard result.isClean else { return nil }
        var parts: [String] = []
        if result.created > 0 { parts.append(L10n.plural("%lld created", result.created)) }
        if result.updated > 0 { parts.append(L10n.plural("%lld updated", result.updated)) }
        if result.alreadyCurrent > 0 { parts.append(L10n.plural("%lld already current", result.alreadyCurrent)) }
        guard !parts.isEmpty else { return nil }
        title = L10n.text("Metadata (XMP) complete")
        detail = parts.joined(separator: " · ")
    }

    /// Every requested item verified in the album, with nothing to explain.
    init?(album report: PhotosOrganizationReport) {
        guard report.disposition == .completed, report.requested > 0, report.verified == report.requested,
              report.missing == 0, report.uncertain == 0, report.unprocessed == 0, report.message == nil,
              let album = report.destinationPath else { return nil }
        title = L10n.text("Album addition complete")
        detail = L10n.plural("%lld photos added to %@", report.verified, arguments: [album])
    }

    /// Spoken once when the panel appears.
    var announcement: String { SpokenSummary.announcement(title: title, detail) }
}

/// The one status notice over the session; a new one replaces the current.
enum SessionStatusNotice: Equatable, Identifiable {
    case export(ExportCompletionNotice)
    case sourceOperation(SourceOperationNotice)
    case countReport(CountReportNotice)

    var id: UUID {
        switch self {
        case .export(let notice): notice.id
        case .sourceOperation(let notice): notice.id
        case .countReport(let notice): notice.id
        }
    }

    /// Export's and the count reports' panels close themselves and end when
    /// the session leaves Ready; Rename and Organize stay through their
    /// refresh until closed.
    var closesItself: Bool {
        if case .sourceOperation = self { return false }
        return true
    }

}
