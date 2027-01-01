import SwiftUI

/// Shared by the toolbar menu and the File menu.
struct CleanUpMenuItems: View {
    @ObservedObject var store: SessionStore

    var body: some View {
        trashButton(store.selectionCleanUpTitle, .selection)
        Divider()
        Picker(L10n.text("Scope for Actions Below"), selection: $store.cleanUpScope) {
            cleanUpScopeLabel(store.archiveAllScopeLabel, scope: .all)
                .tag(CleanUpScope.all)
            cleanUpScopeLabel(L10n.text("Filtered"), scope: .filtered)
                .tag(CleanUpScope.filtered)
            cleanUpScopeLabel(L10n.text("Selected"), scope: .selected)
                .tag(CleanUpScope.selected)
        }
        .pickerStyle(.inline)
        .disabled(store.isNewFileOperationBlocked)
        Divider()
        trashButton(L10n.text("Trash No…"), .trashNo)
        trashButton(L10n.text("Trash No + Unmarked…"), .keepOnlyYes)
        // Apple Photos keeps a RAW and its JPEG as one item.
        if store.photosBatch == nil {
            Divider()
            trashButton(L10n.text("Trash Paired JPEGs…"), .pairedJPEGs)
            trashButton(L10n.text("Trash Paired RAWs…"), .pairedRAWs)
        }
    }

    private func trashButton(_ title: String, _ mode: CleanUpMode) -> some View {
        Button(title) { store.requestCleanUp(mode) }
            .disabled(!store.canCleanUp || !store.hasCleanUpTargets(for: mode))
    }

    private func cleanUpScopeLabel(_ title: String, scope: CleanUpScope) -> Text {
        Text("\(title) (\(L10n.number(store.cleanUpScopeCount(for: scope))))")
    }
}
