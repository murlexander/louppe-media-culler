import SwiftUI

/// VoiceOver reads the pair as one element. Info's shooting rows don't use it:
/// their visible labels are abbreviated or hidden.
struct LabeledReadout<Value: View>: View {
    let label: String
    var labelStyle: HierarchicalShapeStyle = .secondary
    var spacing: CGFloat = 1
    @ViewBuilder let value: Value

    var body: some View {
        VStack(alignment: .leading, spacing: spacing) {
            Text(label)
                .font(.caption)
                .foregroundStyle(labelStyle)
            value
        }
        .accessibilityElement(children: .combine)
    }
}
