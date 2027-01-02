import SwiftUI

/// How wide the toolbar's status is now. A filter, a selection or a first No
/// changes it, and only `FolderToolbarItem` observes it: in `SessionView`'s own
/// state each change would redraw the session window a second time.
@MainActor
final class ToolbarStatusWidth: ObservableObject {
    @Published var points: CGFloat = 180
}

/// The folder's button, whose name gets what the other buttons and the status
/// leave. The toolbar moves items that don't fit into its overflow menu instead
/// of compressing them, and a hidden button is worse than a shortened name,
/// whose tooltip has the full path. The item observes the status, not the label
/// in it: the toolbar doesn't make room for a label that resizes by itself.
struct FolderToolbarItem<FolderButton: View>: ToolbarContent {
    @ObservedObject var status: ToolbarStatusWidth
    /// The toolbar's width without its buttons.
    let room: CGFloat
    @ViewBuilder let button: (_ nameWidth: CGFloat) -> FolderButton

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            button(min(max(room - status.points, 64), 220))
        }
    }
}

/// What a toolbar button shows.
struct ToolbarButtonLook: Equatable {
    let isEnabled: Bool
    let symbol: String
    /// For VoiceOver and the overflow menu.
    let title: String
    let help: String
    var isActive = false
    /// The text beside the folder's symbol, and the most room it gets.
    var name = ""
    var nameWidth: CGFloat = 0
    var isAnimated = false

    #if LOUPPE_TEST_SEAMS
    @MainActor static var didDraw: ((ToolbarButtonLook) -> Void)?
    #endif
}

/// Every step redraws `SessionView`, and its toolbar buttons are a large part of
/// that, so a button is drawn again only when its look changes. Draw it from the
/// look alone: anything else read here would go stale. Actions read the store.
struct ToolbarButton<Content: View>: View, Equatable {
    let look: ToolbarButtonLook
    @ViewBuilder let button: (ToolbarButtonLook) -> Content

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool { lhs.look == rhs.look }

    var body: some View {
        #if LOUPPE_TEST_SEAMS
        let _ = ToolbarButtonLook.didDraw?(look)
        #endif
        button(look)
            .accessibilityLabel(look.title)
            .help(look.help)
            .disabled(!look.isEnabled)
    }
}

/// Gallery, Grid or Map. Every step redraws `SessionView`, and drawing the
/// segmented control again is a large part of that, so the picker is redrawn
/// only when something in it changes.
struct ViewModePicker: View, Equatable {
    let selection: Binding<ViewMode>
    /// The selection's value now; the binding of an older picker reads the same.
    let mode: ViewMode
    /// Whose view mode `selection` sets: the opening's or the store's.
    let owner: ObjectIdentifier
    let help: String
    let isEnabled: Bool
    /// A click moves the control's segment at once. If the view changes back
    /// before the next redraw, nothing above changed, yet the control must follow.
    @State private var clicks = 0

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.mode == rhs.mode && lhs.owner == rhs.owner && lhs.help == rhs.help
            && lhs.isEnabled == rhs.isEnabled
    }

    var body: some View {
        let _ = clicks
        Picker(L10n.text("View"), selection: Binding(
            get: { selection.wrappedValue },
            set: { selection.wrappedValue = $0; clicks += 1 }
        )) {
            Image(systemName: "photo")
                .accessibilityLabel(L10n.text("Gallery"))
                .tag(ViewMode.gallery)
            Image(systemName: "square.grid.3x3")
                .accessibilityLabel(L10n.text("Grid"))
                .tag(ViewMode.grid)
            Image(systemName: "map")
                .accessibilityLabel(L10n.text("Map"))
                .tag(ViewMode.map)
        }
        .modifier(ViewTabsStyle())
        .tint(Color.louppeFilledAccent)
        .help(help)
        .disabled(!isEnabled)
    }
}

/// The three views are equal choices. The segmented style draws a line between
/// two that aren't selected, which sets Map apart from Gallery and Grid; the
/// tabs style looks the same without it. Older systems have no way to hide it.
private struct ViewTabsStyle: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 27, *) {
            content.pickerStyle(.tabs)
        } else {
            content.pickerStyle(.segmented)
        }
    }
}

/// The filter's state, followed here and not by the window.
struct FilterToolbarButton: View {
    @ObservedObject var store: SessionStore
    let isEnabled: Bool

    var body: some View {
        ToolbarButton(look: ToolbarButtonLook(
            isEnabled: isEnabled, symbol: ToolbarStateIcon.filterSymbol, title: L10n.text("Filter Media"),
            help: L10n.text("Filter media by date, type, duration, subfolder, camera, or lens"),
            isActive: store.isFilterActive)) { look in
            Button { store.isFilterPresented.toggle() } label: {
                ToolbarStateIcon(symbol: look.symbol, isActive: look.isActive)
            }
            .accessibilityValue(look.isActive ? L10n.text("Active") : L10n.text("Not active"))
        }
        .equatable()
    }
}

/// An inactive icon keeps the native style, so that `.disabled` dims it like the others.
struct ToolbarStateIcon: View {
    static let filterSymbol = "line.3.horizontal.decrease.circle"
    static let sortSymbol = "arrow.up.arrow.down.circle"

    let symbol: String
    let isActive: Bool

    static func systemName(_ symbol: String, isActive: Bool) -> String {
        isActive ? symbol + ".fill" : symbol
    }

    var body: some View {
        let image = Image(systemName: Self.systemName(symbol, isActive: isActive))
        if isActive {
            image.foregroundStyle(Color.louppeAccent)
        } else {
            image
        }
    }
}
