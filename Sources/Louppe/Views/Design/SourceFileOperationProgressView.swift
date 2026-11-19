import SwiftUI

/// Rename and Organize while their worker moves files. Shown as soon as the
/// operation starts under the setup step's header; the result sheet appears
/// only after the worker reports. The move can't be cancelled, so there is no
/// action row.
struct SourceFileOperationProgressView: View {
    let title: String
    var subtitle: String? = nil
    let kind: SourceFileChangeKind
    let progress: SourceOrganizationProgress
    let headline: String

    var body: some View {
        SheetForm(title: title, subtitle: subtitle, layout: .fitted) {
            Text(headline)
                .font(.headline)
            ProgressView(
                value: Double(progress.done),
                total: Double(max(progress.total, 1))
            )
            .accessibilityLabel(headline)
            .accessibilityValue(L10n.plural("%@ of %lld files", progress.total, arguments: [L10n.number(progress.done)]))
            Text(L10n.plural("%@ of %lld files", progress.total, arguments: [L10n.number(progress.done)]))
                .foregroundStyle(.secondary)
                .monospacedDigit()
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
