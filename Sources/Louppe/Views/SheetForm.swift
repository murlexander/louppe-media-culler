import SwiftUI

enum SheetFormLayout: Equatable {
    case scrolling
    case grouped
    /// Short progress and result steps: no scroll view, so the sheet can fit
    /// its height to the content (`fittedSheetHeight`).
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
                bodyColumn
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

    private var bodyColumn: some View {
        VStack(alignment: .leading, spacing: 14) {
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 24)
        .padding(.vertical, 18)
    }
}

extension View {
    /// The operation sheet's size: a fixed setup height, or — for progress
    /// and result steps (`height == nil`) — exactly the content's height, so
    /// a few lines never float above an empty area. macOS 15+ also asks the
    /// sheet presentation to fit; on 14 the fixed fitted frame sizes it.
    @ViewBuilder
    func operationSheetFrame(width: CGFloat, height: CGFloat?) -> some View {
        let framed = frame(width: width, height: height)
            .fixedSize(horizontal: false, vertical: height == nil)
        if #available(macOS 15, *) {
            framed.presentationSizing(.fitted)
        } else {
            framed
        }
    }
}

extension SheetForm where Actions == EmptyView {
    /// A step with nothing to choose, such as progress that can't be cancelled,
    /// keeps the header without an empty action row.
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
