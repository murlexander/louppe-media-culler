import SwiftUI

/// How far a running operation has come.
enum OperationProgress {
    /// A bar, read by VoiceOver as `summary`, with `summary` shown below it.
    /// A nil summary is for a headline that already gives the count.
    case determinate(value: Double, total: Double, summary: String?)
    /// A moving bar, until the step knows its total.
    case indeterminate
}

/// The ✕ that stops or cancels a running step. Escape runs every ✕;
/// Copy's still asks first ("Stop copying?").
struct OperationProgressStop {
    /// The action's name ("Stop Copying…", "Cancel"); its accessibility
    /// label and tooltip.
    let title: String
    var isEnabled = true
    /// VoiceOver lands on it when the step appears.
    var focusesOnAppear = false
    let action: () -> Void
}

/// The one progress layout, for Clean Up's panel and every progress step in
/// a sheet: centered headline, the bar with its stop ✕ beside it when the
/// step can be stopped, the count, then any notes. Place it in a
/// `FloatingStatusPanel` or an `OperationProgressSheet`, which supply the
/// width, spacing and padding.
struct OperationProgressContent<Notes: View>: View {
    let headline: String
    let progress: OperationProgress
    /// The bar's spoken name.
    let accessibilityLabel: String
    var stop: OperationProgressStop?
    @ViewBuilder var notes: () -> Notes

    @AccessibilityFocusState private var isStopFocused: Bool

    var body: some View {
        // The step's heading for VoiceOver.
        FloatingStatusPanelTitle(text: headline)
        HStack(spacing: FloatingStatusPanelMetrics.spacing) {
            bar
            stopButton
        }
        if case .determinate(_, _, let summary?) = progress {
            Text(summary)
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
        notes()
    }

    @ViewBuilder
    private var bar: some View {
        switch progress {
        case .determinate(let value, let total, let summary):
            ProgressView(value: value, total: total)
                .accessibilityLabel(accessibilityLabel)
                .accessibilityValue(summary ?? "")
        case .indeterminate:
            ProgressView()
                .progressViewStyle(.linear)
                .accessibilityLabel(accessibilityLabel)
        }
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

extension OperationProgressContent where Notes == EmptyView {
    init(headline: String, progress: OperationProgress, accessibilityLabel: String,
         stop: OperationProgressStop? = nil) {
        self.init(headline: headline, progress: progress, accessibilityLabel: accessibilityLabel,
                  stop: stop) { EmptyView() }
    }
}

/// A running operation in a sheet, laid out as Clean Up's status panel
/// (`OperationProgressContent` in `FloatingStatusPanelMetrics`). No title
/// header or action row. The sheet is the surface: it takes the panel's
/// outer width and hugs this content (`operationSheetFrame(…isProgress:)`).
/// Steps that can't be stopped pass no `stop`.
struct OperationProgressSheet<Notes: View>: View {
    typealias Progress = OperationProgress
    typealias Stop = OperationProgressStop
    typealias Metrics = FloatingStatusPanelMetrics

    let headline: String
    let progress: Progress
    /// The bar's spoken name.
    let accessibilityLabel: String
    var stop: Stop?
    @ViewBuilder var notes: () -> Notes

    var body: some View {
        VStack(spacing: Metrics.spacing) {
            OperationProgressContent(headline: headline, progress: progress,
                                     accessibilityLabel: accessibilityLabel, stop: stop, notes: notes)
        }
        .frame(width: Metrics.width)
        .padding(Metrics.padding)
        .background(Color.appBackground)
        .tint(Color.louppeAccent)
        .controlSize(.regular)
    }
}

extension OperationProgressSheet where Notes == EmptyView {
    init(headline: String, progress: Progress, accessibilityLabel: String, stop: Stop? = nil) {
        self.init(headline: headline, progress: progress, accessibilityLabel: accessibilityLabel,
                  stop: stop) { EmptyView() }
    }
}

/// A note under a running operation's progress (keep Louppe open, what Stop
/// keeps): one centered type style for every progress step.
struct OperationProgressNote: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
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
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// The round ✕ that stops a running step in a progress sheet and closes
/// every status panel. Its accessibility label and tooltip are `title`. The
/// bezel stays 24 points; clicks land in a 36-point square around it
/// (Docs/MACOS_INPUT.md), which the neighbours' spacing leaves free.
struct RoundCloseButton: View {
    /// The one switch for the ✕'s color, everywhere it appears. A bordered
    /// button's glyph otherwise takes the window's purple `.tint` while the
    /// window is active, so the gray is set here rather than inherited.
    static let glyphTint: Color = .secondary
    static let hitTarget: CGFloat = 36

    let title: String
    let action: () -> Void

    var body: some View {
        RoundAccessoryButton(symbol: "xmark", title: title, hitTarget: Self.hitTarget, action: action)
            .tint(Self.glyphTint)
            .help(title)
    }
}
