import SwiftUI

/// Info's value row, as Color label: caption on the leading side, the current
/// value and its menu indicator on the trailing side. A long value is cut at
/// its tail to fit the pane; menus and VoiceOver keep the full name.
struct InfoValueRow<Control: View>: View {
    let title: String
    @ViewBuilder var control: () -> Control

    var body: some View {
        HStack(spacing: 8) {
            Text(verbatim: title)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize()
            Spacer(minLength: 0)
            control()
        }
    }
}
