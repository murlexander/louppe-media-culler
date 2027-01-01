import Foundation

/// A clean Rename, Organize or restore result in the status panel. It stays
/// until closed, because the session refresh and the Undo offer follow it.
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

/// A clean Metadata (XMP) or Add to Album result in the status panel: one count
/// line. Problems keep their detailed sheet.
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
