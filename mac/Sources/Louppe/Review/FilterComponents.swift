import SwiftUI

struct FilterCountLabel: View {
    let label: String
    let count: Int

    var body: some View {
        HStack {
            Text(label)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            Text(L10n.number(count))
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
    }
}

/// The two bulk choices in a facet checklist. The facet owns their effects.
struct FilterSelectionActions: View {
    let selectAllTitle: String
    let clearTitle: String
    let selectAll: () -> Void
    let clear: () -> Void

    var body: some View {
        HStack {
            Button(selectAllTitle, action: selectAll)
            Button(clearTitle, action: clear)
            Spacer()
        }
        .buttonStyle(.borderless)
        .tint(Color.primary)
        .controlSize(.small)
    }
}

/// A Filter facet with a trailing status when it narrows the results.
struct FilterDisclosureSection<Content: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let title: String
    @Binding var isExpanded: Bool
    var isActive = false
    private let content: Content

    init(
        title: String,
        isExpanded: Binding<Bool>,
        isActive: Bool = false,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.isActive = isActive
        _isExpanded = isExpanded
        self.content = content()
    }

    var body: some View {
        // Opening slides the controls in; Reduce Motion shows them at once.
        DisclosureGroup(isExpanded: $isExpanded.animation(reduceMotion ? nil : .snappy(duration: 0.2))) {
            content
                .padding(.bottom, 12)
        } label: {
            HStack(spacing: 6) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Spacer(minLength: 0)
                if isActive {
                    Text(L10n.text("Filtered"))
                        .font(.caption)
                        .foregroundStyle(Color.louppeAccent)
                }
            }
        }
        // One header height whether open or closed, so titles never jump.
        .disclosureGroupStyle(FullWidthDisclosureStyle(minimumHeaderHeight: 38, headerPadding: 8))
    }
}

extension View {
    /// The macOS 26 search bezel strokes 1 point outside the field's frame;
    /// inset it so the visible outline ends on the content edge.
    @ViewBuilder
    func searchBezelInset() -> some View {
        if #available(macOS 26.0, *) {
            padding(.horizontal, 1)
        } else {
            self
        }
    }

    /// Segments share the content width on macOS 26 and later; earlier
    /// systems keep the native fitted control at the leading edge.
    @ViewBuilder
    func fullWidthSegments() -> some View {
        if #available(macOS 26.0, *) {
            buttonSizing(.flexible).frame(maxWidth: .infinity)
        } else {
            fixedSize()
        }
    }
}
