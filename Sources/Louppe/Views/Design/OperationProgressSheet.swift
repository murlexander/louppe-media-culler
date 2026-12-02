import SwiftUI

/// A running operation in a sheet: the headline, the progress bar with its
/// stop ✕ at the trailing end, the count, then any notes. No title header or
/// action row; the sheet hugs this content (`operationSheetFrame`). A step
/// without a measurable total shows a spinner beside the headline, with the
/// ✕ at the end of that row. Steps that can't be stopped pass no `stop`.
struct OperationProgressSheet<Notes: View>: View {
    enum Progress {
        /// A bar, read by VoiceOver as `summary`, with `summary` shown below it.
        /// A nil summary is for a headline that already gives the count.
        case determinate(value: Double, total: Double, summary: String?)
        /// A spinner beside the headline.
        case indeterminate
    }

    /// The ✕ that stops or cancels the step, as the old action-row button did.
    /// Escape runs every ✕; Copy's still asks first ("Stop copying?").
    struct Stop {
        /// The action's existing name ("Stop Copying…", "Cancel"); its
        /// accessibility label and tooltip.
        let title: String
        var isEnabled = true
        /// VoiceOver lands on it when the step appears.
        var focusesOnAppear = false
        let action: () -> Void
    }

    let headline: String
    let progress: Progress
    /// The spinner's or bar's spoken name.
    let accessibilityLabel: String
    var stop: Stop?
    @ViewBuilder var notes: () -> Notes

    @AccessibilityFocusState private var isStopFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch progress {
            case .determinate(let value, let total, let summary):
                headlineText
                HStack(spacing: 10) {
                    ProgressView(value: value, total: total)
                        .accessibilityLabel(accessibilityLabel)
                        .accessibilityValue(summary ?? "")
                    stopButton
                }
                if let summary {
                    Text(summary)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            case .indeterminate:
                HStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel(accessibilityLabel)
                    headlineText
                    Spacer(minLength: 0)
                    stopButton
                }
            }
            notes()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 24)
        .padding(.vertical, 22)
        .background(Color.appBackground)
        .tint(Color.louppeAccent)
        .controlSize(.regular)
    }

    /// The sheet's heading for VoiceOver, as SheetForm's title was.
    private var headlineText: some View {
        Text(headline)
            .font(.headline)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder
    private var stopButton: some View {
        if let stop {
            RoundCloseButton(title: stop.title, action: stop.action)
                .keyboardShortcut(.cancelAction)
                .disabled(!stop.isEnabled)
                .accessibilityFocused($isStopFocused)
                .onAppear { if stop.focusesOnAppear { isStopFocused = true } }
        }
    }
}

extension OperationProgressSheet where Notes == EmptyView {
    init(headline: String, progress: Progress, accessibilityLabel: String, stop: Stop? = nil) {
        self.init(headline: headline, progress: progress, accessibilityLabel: accessibilityLabel,
                  stop: stop) { EmptyView() }
    }
}

/// A note under a running operation's progress (keep Louppe open, what Stop
/// keeps): one type style for every progress sheet.
struct OperationProgressNote: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// What the step is doing now, such as finishing after Cancel: primary and a
/// size above the notes, so it doesn't read as help text.
struct OperationProgressStatus: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.callout)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// The round ✕ that stops a running step in a progress sheet and closes
/// every status panel. Its accessibility label and tooltip are `title`. The
/// bezel stays 24 points; clicks land in a 36-point square around it
/// (Docs/MACOS_INPUT.md), which the neighbours' spacing leaves free.
struct RoundCloseButton: View {
    /// The one switch for the ✕'s color: `nil` keeps the native gray glyph;
    /// `Color.louppeAccent` would make it purple everywhere it appears.
    static let glyphTint: Color? = nil
    static let hitTarget: CGFloat = 36

    let title: String
    let action: () -> Void

    var body: some View {
        if let tint = Self.glyphTint {
            button.foregroundStyle(tint)
        } else {
            button
        }
    }

    private var button: some View {
        RoundAccessoryButton(symbol: "xmark", title: title, hitTarget: Self.hitTarget, action: action)
            .help(title)
    }
}
