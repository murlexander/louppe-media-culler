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

/// A clean Copy or Move result, shown on the status panel after the Export
/// sheet closes. Problems, and an XMP export with its sidecar counts, stay
/// in the sheet, which has room for them.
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
        title = L10n.text("Added to the album")
        detail = L10n.plural("%lld items added to %@", report.verified, arguments: [album])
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
