import SwiftUI

/// Undo and its reminder show only while this change is the next undo step, and
/// Undo restores exactly this change.
struct SourceFileOperationOutcomeView: View {
    @ObservedObject var store: SessionStore
    let outcome: SourceOrganizationOutcome
    let kind: SourceFileChangeKind
    let done: () -> Void

    private var isNextUndo: Bool { store.isNextUndo(recordID: outcome.undoRecordID) }

    var body: some View {
        let message = store.organizationError ?? outcome.message
        SheetForm(title: outcome.title(for: kind), layout: .fitted) {
            // VoiceOver lands here, below the title: first the count, then the problem.
            VStack(alignment: .leading, spacing: 14) {
                Text(outcome.fileCountDescription(for: kind))
                    .font(.headline)
                if let message {
                    Text(message)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(Self.spokenSummary(outcome: outcome, kind: kind, message: message))
            .voiceOverFocusOnAppear()
            if message == nil, !outcome.wasUndo, isNextUndo {
                Text(kind == .rename
                    ? L10n.text("Restore previous filenames with ⌘Z before closing this session.")
                    : L10n.text("Restore the previous layout with ⌘Z before closing this session."))
                    .foregroundStyle(.secondary)
            }
            if case .scanning = store.phase {
                ProgressView(L10n.text("Refreshing the session…"))
            }
        } actions: {
            SheetActions {
                if outcome.offersUndo, isNextUndo {
                    Button(L10n.text("Undo")) { store.undoSourceChange(recordID: outcome.undoRecordID) }
                        .disabled(!store.canUndo)
                }
            } trailing: {
                SheetPrimaryButton(L10n.text("Done"), runsOnReturn: true, action: done)
                    .disabled(store.isFileOperationRunning)
            }
        }
    }

    static func spokenSummary(outcome: SourceOrganizationOutcome, kind: SourceFileChangeKind,
                              message: String?) -> String {
        SpokenSummary.belowHeading(outcome.fileCountDescription(for: kind), message)
    }
}
