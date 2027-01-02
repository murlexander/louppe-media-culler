import SwiftUI

extension TextField {
    func settingsNumericFieldAppearance() -> some View {
        textFieldStyle(.roundedBorder)
            .multilineTextAlignment(.trailing)
            .frame(width: 76)
    }
}
