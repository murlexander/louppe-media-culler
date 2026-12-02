import SwiftUI

/// One width, spacing, padding and corner radius for every status panel.
enum FloatingStatusPanelMetrics {
    static let width: CGFloat = 280
    static let spacing: CGFloat = 8
    static let padding: CGFloat = 18
    static let cornerRadius: CGFloat = 12
    /// The panel's width with its padding; a progress step's sheet takes it.
    static let outerWidth: CGFloat = width + 2 * padding
}

/// The shared container of status panels floating over the session: Clean
/// Up's progress and the finished-operation notices (`SessionStatusPanel`).
/// A progress step in a sheet (`OperationProgressSheet`) uses the same
/// metrics on the sheet's own surface.
/// One width, spacing, padding and corner radius, on the panel surface
/// (Liquid Glass on macOS 26+, otherwise the opaque bordered card).
struct FloatingStatusPanel<Content: View>: View {
    typealias Metrics = FloatingStatusPanelMetrics

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(spacing: Metrics.spacing) {
            content()
        }
        .frame(width: Metrics.width)
        .padding(Metrics.padding)
        .modifier(FloatingControlSurface(
            shape: RoundedRectangle(cornerRadius: Metrics.cornerRadius),
            reduceTransparency: reduceTransparency,
            contrast: contrast,
            role: .panel
        ))
    }
}

/// A status panel's title: headline type and the VoiceOver heading.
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
