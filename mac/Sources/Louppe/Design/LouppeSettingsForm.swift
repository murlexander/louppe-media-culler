import SwiftUI

/// For Settings and setup sheets. The Form is the only scrolling owner.
struct LouppeSettingsForm<Content: View>: View {
    /// The edges that get the form's outer margin. `SheetForm` passes
    /// `.horizontal`, so rows scroll out of sight exactly at its rules.
    var marginEdges: Edge.Set = .all
    @ViewBuilder let content: Content

    var body: some View {
        Form { content }
            .formStyle(.grouped)
            .controlSize(.regular)
            .scrollContentBackground(.hidden)
            .padding(marginEdges)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(Color.appBackground)
            .tint(Color.louppeAccent)
    }
}
