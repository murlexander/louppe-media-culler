import SwiftUI

/// Every action Louppe has, searchable. Fast culling stays on its one-key shortcuts.
struct ActionPaletteView: View {
    @ObservedObject var store: SessionStore
    @AppStorage(ReviewShortcutPreferences.preferenceKey) private var shortcutSettings = ""
    @AppStorage(CommandShortcutPreferences.preferenceKey) private var commandShortcutSettings = ""

    func shortcut(_ action: ReviewShortcutAction) -> String {
        let context = ReviewShortcutContext(viewMode: store.viewMode, mediaKind: store.currentItem?.mediaKind,
                                            isPlayable: store.currentItemPlaysInView)
        return ReviewShortcutPreferences.decode(shortcutSettings)
            .compactHints(for: action, context: context)
            .joined(separator: " / ")
    }

    func commandShortcut(_ action: CommandShortcutAction) -> String {
        CommandShortcutPreferences.decode(commandShortcutSettings).hint(for: action)
    }

    func shortcut(_ action: ReviewShortcutAction, command: CommandShortcutAction) -> String {
        joined(shortcut(action), commandShortcut(command))
    }

    func joined(_ hints: String...) -> String {
        hints.filter { !$0.isEmpty }.joined(separator: " / ")
    }

    @Environment(\.appearsActive) private var appearsActive
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var editorCatalog = PhotoEditorCatalog.shared
    @State private var query = ""
    @State private var selectedActionID: String?
    @State private var selectionRevealGeneration = 0
    @State private var isSearchFocusRequested = false

    var body: some View {
        VStack(spacing: 0) {
            searchField
            Divider()
            actionList
            Divider()
            footer
        }
        .frame(width: 560, height: 480)
        .background(Color.appBackground)
        .onAppear {
            editorCatalog.refreshIfStale()
            chooseFirstEnabledAction()
            isSearchFocusRequested = true
        }
        .onChange(of: query) {
            chooseFirstEnabledAction()
            revealKeyboardSelection()
        }
    }

    private var searchField: some View {
        NativeSearchField(
            text: $query,
            placeholder: L10n.text("Search actions"),
            accessibilityLabel: L10n.text("Search actions"),
            accessibilityIdentifier: "louppe.actionSearch",
            clearAccessibilityLabel: L10n.text("Clear action search"),
            focusRequested: $isSearchFocusRequested,
            onMove: { moveSelection(by: $0) },
            onSubmit: { runSelectedAction() },
            onCancel: { store.dismissActionPalette() }
        )
        .padding(.horizontal, 18)
        .frame(height: 56)
    }

    private var actionList: some View {
        let visibleActions = filteredActions
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(visibleActions.enumerated()), id: \.element.id) {
                        index, action in
                        if query.isEmpty && (index == 0
                            || visibleActions[index - 1].category != action.category) {
                            Text(action.category)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .accessibilityAddTraits(.isHeader)
                                .padding(.top, index == 0 ? 10 : 16)
                                .padding(.horizontal, 18)
                        }
                        actionRow(action)
                            .id(action.id)
                    }
                    if visibleActions.isEmpty {
                        ContentUnavailableView(
                            L10n.text("No matching actions"),
                            systemImage: "magnifyingglass",
                            description: Text(L10n.text("Try a different search term."))
                        )
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 64)
                    }
                }
                .padding(.bottom, 10)
            }
            .accessibilityLabel(L10n.text("Command Palette actions"))
            .onChange(of: selectionRevealGeneration) {
                guard let selectedActionID else { return }
                proxy.scrollTo(selectedActionID, anchor: .center)
            }
        }
    }

    private func actionRow(_ action: ActionPaletteAction) -> some View {
        let isHighlighted = selectedActionID == action.id
        let detail = action.isEnabled ? action.detail : unavailableReason(for: action)
        // Keyboard focus stays in the search field, so the highlighted row looks
        // focused, as in Spotlight, whatever the system accent.
        let emphasized = isHighlighted && appearsActive
        // Translucent captions and hints fall below 4.5:1 on the fill.
        let ink = Color(nsColor: .alternateSelectedControlTextColor)
        let primary = emphasized ? AnyShapeStyle(ink) : AnyShapeStyle(.primary)
        let secondary = emphasized ? AnyShapeStyle(ink) : AnyShapeStyle(.secondary)
        return Button {
            run(action)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: action.symbol)
                    .frame(width: 20)
                    .foregroundStyle(secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(action.title)
                        .foregroundStyle(primary)
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                if let shortcut = action.shortcut, !shortcut.isEmpty {
                    ShortcutHint(keys: shortcut, textStyle: .caption)
                        .foregroundStyle(secondary)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
            .background {
                if isHighlighted {
                    RoundedRectangle(cornerRadius: 7)
                        .fill(emphasized
                            ? Color.louppeFilledAccent : Color(nsColor: .unemphasizedSelectedContentBackgroundColor))
                        .overlay {
                            // The fill is near the dark palette's own tone: this keeps the row's edge above 3:1.
                            if emphasized && colorScheme == .dark {
                                RoundedRectangle(cornerRadius: 7)
                                    .strokeBorder(Color.louppeAccent, lineWidth: 1)
                            }
                        }
                        .padding(.horizontal, 8)
                }
            }
        }
        .buttonStyle(.plain)
        .disabled(!action.isEnabled)
        .opacity(action.isEnabled ? 1 : 0.42)
        .onHover { isHovering in
            if isHovering, action.isEnabled {
                selectedActionID = action.id
            }
        }
        .accessibilityLabel(action.title)
        .accessibilityAddTraits(isHighlighted ? .isSelected : [])
        .accessibilityHint([detail, action.shortcut ?? ""].filter { !$0.isEmpty }.joined(separator: "; "))
    }

    func unavailableReason(for action: ActionPaletteAction) -> String {
        if store.isFileOperationRunning,
           !(action.id == "toggle-raw-jpeg-pairing" && store.isChangingRawJPEGPairingMode) {
            return L10n.text("Wait for the current file operation to finish")
        }
        return action.unavailableReason ?? L10n.text("Not available for the current media or selection")
    }

    private var footer: some View {
        HStack(spacing: 14) {
            if !commandShortcut(.commandPalette).isEmpty {
                footerHint(commandShortcut(.commandPalette), L10n.text("to open"))
            }
            Spacer()
            footerHint("↑↓", L10n.text("choose"))
            footerHint("↵", L10n.text("run"))
            footerHint("Esc", L10n.text("close"))
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 18)
        .frame(height: 38)
    }

    private func footerHint(_ keys: String, _ title: String) -> some View {
        HStack(spacing: 5) {
            ShortcutHint(keys: keys, textStyle: .caption)
            Text(title)
        }
    }

    private var filteredActions: [ActionPaletteAction] {
        ActionPaletteSearch.results(for: query, in: actions)
    }

    private func chooseFirstEnabledAction() {
        selectedActionID = filteredActions.first(where: \.isEnabled)?.id
    }

    private func moveSelection(by offset: Int) {
        let enabled = filteredActions.filter(\.isEnabled)
        guard !enabled.isEmpty else {
            selectedActionID = nil
            return
        }
        guard let currentID = selectedActionID,
              let index = enabled.firstIndex(where: { $0.id == currentID })
        else {
            self.selectedActionID = enabled[0].id
            revealKeyboardSelection()
            return
        }
        let next = (index + offset + enabled.count) % enabled.count
        selectedActionID = enabled[next].id
        revealKeyboardSelection()
    }

    private func revealKeyboardSelection() {
        selectionRevealGeneration &+= 1
    }

    private func runSelectedAction() {
        guard let action = filteredActions.first(where: { $0.id == selectedActionID }) else { return }
        run(action)
    }

    private func run(_ action: ActionPaletteAction) {
        guard action.isEnabled else { return }
        store.dismissActionPalette(then: action.perform)
    }
}
