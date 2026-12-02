import SwiftUI

enum SheetFormLayout: Equatable {
    case scrolling
    case grouped
    /// Short progress and result steps: the sheet takes the content's height
    /// (`operationSheetFrame`) up to `SheetForm.maximumFittedBodyHeight`;
    /// longer content scrolls and the actions stay visible.
    case fitted
}

/// Keeps lengthy setup and review text scrollable without moving the actions.
/// Shared header, margins, and native control sizing for operation sheets.
struct SheetForm<Content: View, Actions: View>: View {
    let title: String
    let subtitle: String?
    let layout: SheetFormLayout
    @ViewBuilder var content: () -> Content
    @ViewBuilder var actions: () -> Actions
    private var showsActions = true

    init(
        title: String,
        subtitle: String? = nil,
        layout: SheetFormLayout = .scrolling,
        @ViewBuilder content: @escaping () -> Content,
        @ViewBuilder actions: @escaping () -> Actions
    ) {
        self.title = title
        self.subtitle = subtitle
        self.layout = layout
        self.content = content
        self.actions = actions
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.title2.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                if let subtitle {
                    Text(subtitle)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 24)
            .padding(.top, 22)
            .padding(.bottom, 18)
            Divider()
            if layout == .grouped {
                LouppeSettingsForm {
                    content()
                }
            } else if layout == .fitted {
                // The scroll view hugs short content; past the cap it scrolls.
                CappedHeightLayout(maxHeight: Self.maximumFittedBodyHeight) {
                    ScrollView { bodyColumn }
                        .scrollBounceBehavior(.basedOnSize)
                }
            } else {
                ScrollView { bodyColumn }
                    .scrollBounceBehavior(.basedOnSize)
            }
            if showsActions {
                Divider()
                actions()
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 14)
            }
        }
        .background(Color.appBackground)
        .tint(Color.louppeAccent)
        .controlSize(.regular)
    }

    /// Keeps a fitted sheet within the 620-point setup height.
    static var maximumFittedBodyHeight: CGFloat { 420 }

    private var bodyColumn: some View {
        VStack(alignment: .leading, spacing: 14) {
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 24)
        .padding(.vertical, 18)
    }
}

/// Sizes its one child to the child's ideal height, at most `maxHeight`, so a
/// scroll view hugs short content and scrolls long content.
private struct CappedHeightLayout: Layout {
    let maxHeight: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let child = subviews.first else { return .zero }
        let ideal = child.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: proposal.width ?? ideal.width,
                      height: min(ideal.height, maxHeight, proposal.height ?? .infinity))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

extension View {
    /// The operation sheet's size: a fixed setup height, or — for progress
    /// and result steps (`height == nil`) — exactly the content's height, so
    /// a few lines never float above an empty area. The default sheet sizing
    /// follows this frame whenever a step changes height. Don't add
    /// `presentationSizing(.fitted)`: on macOS 27 it pins the sheet window
    /// to its first height and then only updates the window's size limits, so
    /// a short result floats in the setup height (`OperationSheetSizingTests`).
    func operationSheetFrame(width: CGFloat, height: CGFloat?) -> some View {
        frame(width: width, height: height)
            .fixedSize(horizontal: false, vertical: height == nil)
    }
}

extension SheetForm where Actions == EmptyView {
    /// A step with nothing to choose keeps the header without an empty
    /// action row. (Running operations use `OperationProgressSheet`.)
    init(
        title: String,
        subtitle: String? = nil,
        layout: SheetFormLayout = .scrolling,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.init(title: title, subtitle: subtitle, layout: layout, content: content) { EmptyView() }
        showsActions = false
    }
}
