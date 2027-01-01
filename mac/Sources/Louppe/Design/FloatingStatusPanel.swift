import SwiftUI

enum FloatingStatusPanelMetrics {
    static let width: CGFloat = 280
    static let spacing: CGFloat = 8
    static let padding: CGFloat = 18
    static let cornerRadius: CGFloat = 12
}

/// The container of every job's progress (`ProgressPanel`) and of the
/// finished-operation notices (`SessionStatusPanel`).
struct FloatingStatusPanel<Content: View>: View {
    typealias Metrics = FloatingStatusPanelMetrics

    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(spacing: Metrics.spacing) {
            content()
        }
        // The system secondary ink measured 2.9:1 on live glass, too faint for
        // caption text. This is what `.secondary` means inside a panel.
        .foregroundStyle(Color.primary, Color.primary.opacity(0.75))
        .frame(width: Metrics.width)
        .padding(Metrics.padding)
        .modifier(FloatingControlSurface(shape: RoundedRectangle(cornerRadius: Metrics.cornerRadius), role: .panel))
    }
}

struct FloatingStatusPanelTitle: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.headline)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }
}
