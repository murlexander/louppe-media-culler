import SwiftUI

/// A finished operation's status over the session, built like
/// `CleanUpProgressPanel`: the same panel glass (opaque under Reduce
/// Transparency), padding, position and type scale. Title, detail, optional
/// extra lines and a refreshing line, one action and the Close ✕. Export's
/// panel closes itself after `closesAfter` unless the pointer rests on it, a
/// button has keyboard focus or VoiceOver runs; Rename and Organize pass nil
/// and stay until closed.
struct SessionStatusPanel: View {
    struct Action {
        let title: String
        var isEnabled = true
        let run: () -> Void
    }

    private enum Control: Hashable { case action, close }

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @State private var isHovered = false
    @FocusState private var focusedControl: Control?
    let title: String
    let detail: String
    var lines: [String] = []
    /// A spinner line, such as "Refreshing the session…".
    var activity: String? = nil
    var action: Action? = nil
    /// Nil: the panel stays until closed.
    var closesAfter: Duration? = nil
    let dismiss: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            Text(title)
                .font(.headline)
            Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineLimit(4)
                .truncationMode(.middle)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(lines, id: \.self) { line in
                Text(line)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let activity {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.small)
                    Text(activity)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            }
            HStack(spacing: 8) {
                if let action {
                    Button(action.title, action: action.run)
                        .buttonStyle(.bordered)
                        .disabled(!action.isEnabled)
                        .focused($focusedControl, equals: .action)
                }
                RoundCloseButton(title: L10n.text("Close"), action: dismiss)
                    .focused($focusedControl, equals: .close)
            }
            .padding(.top, 4)
        }
        // Clean Up's progress width, so the panels read as one family.
        .frame(width: 280)
        .padding(18)
        .modifier(FloatingControlSurface(
            shape: RoundedRectangle(cornerRadius: 12),
            reduceTransparency: reduceTransparency,
            contrast: contrast,
            role: .panel
        ))
        .accessibilityElement(children: .contain)
        .onHover { isHovered = $0 }
        .task(id: closesItself) {
            guard closesItself, let closesAfter else { return }
            do { try await Task.sleep(for: closesAfter) } catch { return }
            dismiss()
        }
    }

    private var closesItself: Bool {
        closesAfter != nil
            && Self.closesItself(hovered: isHovered, focused: focusedControl != nil, voiceOver: voiceOverEnabled)
    }

    /// The timer runs only while nobody is using the panel. Each pause
    /// restarts the full duration once it ends.
    static func closesItself(hovered: Bool, focused: Bool, voiceOver: Bool) -> Bool {
        !hovered && !focused && !voiceOver
    }
}

extension SessionStatusPanel {
    /// The Rename/Organize result's Undo: shown only while this change is
    /// the next undo step (`isNextUndo`), so it never undoes something else;
    /// disabled while ⌘Z can't run. A restore has none.
    static func undoAction(for notice: SourceOperationNotice, isNextUndo: Bool, canUndo: Bool,
                           undo: @escaping () -> Void) -> Action? {
        guard notice.offersUndo, isNextUndo else { return nil }
        return Action(title: L10n.text("Undo"), isEnabled: canUndo, run: undo)
    }
}
