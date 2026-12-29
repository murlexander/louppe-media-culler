import SwiftUI

extension TextField {
    /// Matches the numeric editors in Settings while callers own their drafts.
    func settingsNumericFieldAppearance() -> some View {
        textFieldStyle(.roundedBorder)
            .multilineTextAlignment(.trailing)
            .frame(width: 76)
    }
}
