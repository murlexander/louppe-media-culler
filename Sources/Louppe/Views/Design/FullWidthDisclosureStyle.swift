import SwiftUI

/// Render the native disclosure indicator while the header button owns its
/// entire padded rectangle. Expanded editors remain outside that button.
struct FullWidthDisclosureStyle: DisclosureGroupStyle {
    var minimumHeaderHeight: CGFloat? = 32
    var headerPadding: CGFloat = 0
    var expandedBottomPadding: CGFloat? = nil

    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { configuration.isExpanded.toggle() } label: {
                DisclosureGroup(isExpanded: .constant(configuration.isExpanded)) {
                    EmptyView()
                } label: {
                    configuration.label
                }
                .disclosureGroupStyle(.automatic)
                .allowsHitTesting(false)
                .padding(.top, headerPadding)
                .padding(.bottom, configuration.isExpanded ? expandedBottomPadding ?? headerPadding : headerPadding)
                .frame(maxWidth: .infinity, minHeight: minimumHeaderHeight, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityRepresentation {
                DisclosureGroup(isExpanded: configuration.$isExpanded) {
                    EmptyView()
                } label: {
                    configuration.label
                }
                .disclosureGroupStyle(.automatic)
            }
            if configuration.isExpanded { configuration.content }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
