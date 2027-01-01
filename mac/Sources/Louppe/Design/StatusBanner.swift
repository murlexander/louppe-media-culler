import SwiftUI

/// A full-width notice above the window's content. Set `focusOnAppear` only when a
/// warning needs attention at once.
/// `.inline` sits below content inside a pane: no divider, and its actions are one
/// trailing row, or one column of equal width when they don't fit. `.column` is a strip
/// in a column that has side margins of its own (Welcome).
struct StatusBanner<Message: View, Actions: View>: View {
    enum Emphasis {
        case notice
        case warning
    }

    enum Placement {
        case strip
        case inline
        case column

        var horizontalPadding: CGFloat { self == .column ? 0 : 14 }
        var showsDivider: Bool { self != .inline }
    }

    let systemImage: String
    let emphasis: Emphasis
    let placement: Placement
    struct Dismissal {
        let label: String
        let action: () -> Void
    }

    let voiceOverLabel: String?
    let focusOnAppear: Bool
    let dismissal: Dismissal?
    @ViewBuilder var message: () -> Message
    @ViewBuilder var actions: () -> Actions
    @AccessibilityFocusState private var isMessageFocused: Bool

    init(
        systemImage: String,
        emphasis: Emphasis = .notice,
        placement: Placement = .strip,
        voiceOverLabel: String? = nil,
        focusOnAppear: Bool = false,
        dismissal: Dismissal? = nil,
        @ViewBuilder message: @escaping () -> Message,
        @ViewBuilder actions: @escaping () -> Actions
    ) {
        self.systemImage = systemImage
        self.emphasis = emphasis
        self.placement = placement
        self.voiceOverLabel = voiceOverLabel
        self.focusOnAppear = focusOnAppear
        self.dismissal = dismissal
        self.message = message
        self.actions = actions
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                AdaptiveControlLayout(spacing: 12, separatesGroups: true,
                                      minimumLeadingWidth: 240) {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Image(systemName: systemImage)
                            .foregroundStyle(emphasis == .warning ? Color.orange : .secondary)
                            .accessibilityHidden(true)
                        accessibleMessage
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if placement == .inline {
                        AdaptiveControlLayout(spacing: 12, fitsColumnToWidestChild: true) {
                            actions()
                        }
                        .louppeAdaptiveButtonSizing()
                    } else {
                        actions()
                    }
                }
                .bannerButtonSizing(placement != .inline)
                .frame(maxWidth: .infinity)
                if let dismissal {
                    Button(action: dismissal.action) {
                        Image(systemName: "xmark")
                            .frame(width: 36, height: 36)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .fixedSize()
                    .help(dismissal.label)
                    .accessibilityLabel(dismissal.label)
                }
            }
            .padding(.horizontal, placement.horizontalPadding)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            if placement.showsDivider { Divider() }
        }
        .background(Color.appBackground)
        .accessibilityElement(children: .contain)
    }

    private var accessibleMessage: some View {
        labeledMessage
            .accessibilityFocused($isMessageFocused)
            .onAppear {
                if focusOnAppear { isMessageFocused = true }
            }
    }

    @ViewBuilder
    private var labeledMessage: some View {
        let content = message()
            .font(.callout)
            .fixedSize(horizontal: false, vertical: true)
        if let voiceOverLabel {
            content.accessibilityLabel(voiceOverLabel)
        } else {
            content
        }
    }
}

private extension View {
    /// A strip's stacked actions fill its column; inline actions stay fitted.
    @ViewBuilder
    func bannerButtonSizing(_ fills: Bool) -> some View {
        if fills { louppeAdaptiveButtonSizing() } else { self }
    }
}

extension StatusBanner where Actions == EmptyView {
    init(
        systemImage: String,
        emphasis: Emphasis = .notice,
        placement: Placement = .strip,
        voiceOverLabel: String? = nil,
        focusOnAppear: Bool = false,
        dismissal: Dismissal? = nil,
        @ViewBuilder message: @escaping () -> Message
    ) {
        self.init(
            systemImage: systemImage,
            emphasis: emphasis,
            placement: placement,
            voiceOverLabel: voiceOverLabel,
            focusOnAppear: focusOnAppear,
            dismissal: dismissal,
            message: message,
            actions: { EmptyView() }
        )
    }
}
