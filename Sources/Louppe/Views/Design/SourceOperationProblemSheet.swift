import SwiftUI

/// A Rename, Organize or restore result with problems, in its own sheet at
/// RootView. The job itself showed in the glass progress panel.
struct SourceOperationProblemSheet: View {
    @ObservedObject var store: SessionStore
    let problem: SourceOperationProblem

    private var width: CGFloat {
        if problem.kind == .rename, case .single = store.fileRenamingPresentationMode { return 540 }
        return 680
    }

    var body: some View {
        SourceFileOperationOutcomeView(store: store, outcome: problem.outcome, kind: problem.kind) {
            store.dismissSourceOperationProblem()
        }
        .operationSheetFrame(width: width, height: nil)
        .background(Color.appBackground)
        .tint(Color.louppeAccent)
        .controlSize(.regular)
    }
}

/// The save that must succeed before Rename or Organize moves files failed:
/// the setup or review sheet keeps it, with Retry Saving.
struct SourceOperationSaveError: View {
    @ObservedObject var store: SessionStore
    let message: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(message, systemImage: "exclamationmark.triangle")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button(L10n.text("Retry Saving")) {
                store.organizationError = nil
                store.retryPersistence()
            }
            .disabled(!store.canRetryPersistence)
        }
        .accessibilityElement(children: .combine)
    }
}

/// The save before Rename or Organize moves files, inline beside the
/// sheet's actions, which wait for it.
struct SourceOperationSavingStatus: View {
    @ObservedObject var store: SessionStore

    var body: some View {
        if store.isSourceChangeSaving {
            ProgressView().controlSize(.small)
            Text(L10n.text("Saving review decisions…"))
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
