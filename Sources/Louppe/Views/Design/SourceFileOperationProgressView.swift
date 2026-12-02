import SwiftUI

/// Rename and Organize while their worker moves files, shown as soon as the
/// operation starts; the result sheet appears only after the worker reports.
/// The move can't be cancelled, so there is no ✕.
struct SourceFileOperationProgressView: View {
    let kind: SourceFileChangeKind
    let progress: SourceOrganizationProgress
    let headline: String

    var body: some View {
        let count = L10n.plural("%@ of %lld files", progress.total, arguments: [L10n.number(progress.done)])
        OperationProgressSheet(
            headline: headline,
            progress: .determinate(
                value: Double(progress.done),
                total: Double(max(progress.total, 1)),
                summary: count
            ),
            accessibilityLabel: headline
        ) {
            Text(KeepOpenNote.sourceOperation(kind, action: progress.action))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

/// The progress line that asks to keep Louppe open, naming the operation.
enum KeepOpenNote {
    static func export(_ mode: ExportMode) -> String {
        mode == .move
            ? L10n.text("Keep Louppe open until moving finishes.")
            : L10n.text("Keep Louppe open until copying finishes.")
    }

    static func sourceOperation(_ kind: SourceFileChangeKind, action: SourceOrganizationProgress.Action) -> String {
        if action == .restoring { return L10n.text("Keep Louppe open until restoring finishes.") }
        return kind == .rename
            ? L10n.text("Keep Louppe open until renaming finishes.")
            : L10n.text("Keep Louppe open until moving finishes.")
    }
}
