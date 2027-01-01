import SwiftUI

/// The toolbar's text about the session. It follows the current photo and the
/// saves in a body of its own, so that they don't redraw the window.
struct ReviewStatus: View {
    @ObservedObject var store: SessionStore
    @ObservedObject var activity: SaveActivity
    let maxTextWidth: CGFloat
    /// The status opens only the quick-start tips, while they are enabled.
    @AppStorage("louppe.showQuickStart") private var showsTips = true

    var body: some View {
        Group {
            if showsTips {
                Button { store.isReviewStatusPresented.toggle() } label: {
                    label
                }
                .buttonStyle(.plain)
                .popover(isPresented: $store.isReviewStatusPresented, arrowEdge: .bottom) {
                    SessionReviewStatus(store: store)
                        .louppePopoverSurface()
                        .localizedInterface()
                }
                .accessibilityLabel(L10n.text("Review tips"))
                .accessibilityValue("\(subtitle), \(store.sessionSaveStatus)")
            } else {
                label
                    .accessibilityElement(children: .combine)
            }
        }
        .onChange(of: showsTips) {
            if !showsTips { store.isReviewStatusPresented = false }
        }
    }

    private var label: some View {
        SessionPrincipalStatus(
            title: Text(subtitle).monospacedDigit(),
            detail: Text(store.sessionSaveStatus),
            maxTextWidth: maxTextWidth,
            showsDisclosure: showsTips
        ) {
            // Always present, so that the text doesn't shift when it shows.
            SessionActivitySpinner(activity: store.galleryActivity,
                                   isChangingRawJPEGPairingMode: store.isChangingRawJPEGPairingMode,
                                   isAnalyzingDuplicateBursts: store.isDuplicateBurstAnalysisRunning)
        }
        .contentShape(Rectangle())
        .help(subtitle)
    }

    private var subtitle: String {
        guard !store.items.isEmpty else { return "" }
        let position = store.currentVisiblePosition.map { $0 + 1 } ?? 0
        var text = L10n.text("Item \(L10n.number(position)) of \(L10n.number(store.visibleIndices.count))")
        if store.isFilterActive {
            text += L10n.text(" (of \(L10n.number(store.archiveScopeCount)) total)")
        }
        // No appears only once something is marked No. Unmarked is a normal state, not a backlog.
        text += L10n.text("  ·  \(L10n.number(store.archiveYesCount)) Yes")
        if store.archiveNoCount > 0 {
            text += L10n.text("  ·  \(L10n.number(store.archiveNoCount)) No")
        }
        if store.archiveMixedCount > 0 {
            text += L10n.text("  ·  \(L10n.number(store.archiveMixedCount)) mixed")
        }
        if store.selectedIndices.count > 1 {
            text += L10n.text("  ·  \(L10n.number(store.selectedIndices.count)) selected")
        }
        if store.isGroupedReviewActive {
            text += L10n.text("  ·  grouped review")
        }
        return text
    }
}

/// Gallery decodes change the spinner several times per step; observing them
/// here keeps those changes from redrawing the session window.
private struct SessionActivitySpinner: View {
    @ObservedObject var activity: GalleryActivity
    let isChangingRawJPEGPairingMode: Bool
    let isAnalyzingDuplicateBursts: Bool

    var body: some View {
        SessionActivityIndicator(isActive:
                activity.fullImageLoads > 0
                    || isChangingRawJPEGPairingMode
                    || isAnalyzingDuplicateBursts,
            label:
                isAnalyzingDuplicateBursts
                    ? L10n.text("Analyzing duplicate and burst groups locally")
                    : isChangingRawJPEGPairingMode
                    ? L10n.text("Preparing separate JPEG metadata")
                    : L10n.text("Loading photo preview")
            )
    }
}

/// Ready's centered toolbar status, showing opening progress and why marking
/// is off instead. The count covers the whole archive, never only the shown
/// folder or the cached files.
struct OpeningSessionStatus: View {
    let state: OpeningSessionState
    let progress: SessionOpeningProgress?
    var isNarrow = false
    /// With the spinner this leaves a 900-point window about 120 points for
    /// the folder's name (see `FolderToolbarItem`).
    static let narrowWidth: CGFloat = 156

    var body: some View {
        let title = L10n.text(state.isCached || state.scope != nil ? "Checking folder…" : "Loading photo details…")
        let count = progress?.archiveCount
        let detail = L10n.text("You can start marking when this finishes")
        SessionPrincipalStatus(
            title: Text(verbatim: [title, count].compactMap { $0 }.joined(separator: " ")).monospacedDigit(),
            // When both don't fit, the count gives way, never the words.
            shortTitle: Text(verbatim: title),
            detail: Text(verbatim: detail),
            shortDetail: Text(L10n.text("Marking starts after this")),
            maxTextWidth: isNarrow ? Self.narrowWidth : nil
        ) {
            SessionActivityIndicator(isActive: true, label: title)
        }
        .help(detail)
        // The count is the element's value, read when VoiceOver lands on it;
        // the label stays the same while it ticks.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title) \(detail)")
        .accessibilityValue(count ?? "")
        .accessibilityAddTraits(.updatesFrequently)
    }
}

struct SessionPrincipalStatus<Activity: View>: View {
    let title: Text
    var shortTitle: Text? = nil
    let detail: Text?
    var shortDetail: Text? = nil
    var maxTextWidth: CGFloat? = nil
    var showsDisclosure = false
    @ViewBuilder var activity: () -> Activity

    var body: some View {
        HStack(spacing: 8) {
            VStack(spacing: 2) {
                fitting(title, or: shortTitle)
                    .font(.subheadline)
                    .lineLimit(1)
                    // The longest translated first line needs 171 points.
                    .minimumScaleFactor(maxTextWidth == nil ? 1 : 0.9)
                if let detail {
                    fitting(detail, or: shortDetail)
                        .font(.caption)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: maxTextWidth)
            .foregroundStyle(.secondary)
            activity()
            if showsDisclosure {
                Image(systemName: "chevron.down")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// Ready's text has no shorter form; measuring it to choose costs a layout per step.
    @ViewBuilder
    private func fitting(_ text: Text, or short: Text?) -> some View {
        if let short {
            ViewThatFits(in: .horizontal) {
                text
                short
            }
        } else {
            text
        }
    }
}

struct SessionActivityIndicator: View {
    let isActive: Bool
    let label: String

    var body: some View {
        ProgressView()
            .controlSize(.small)
            .opacity(isActive ? 1 : 0)
            .accessibilityLabel(label)
            .accessibilityHidden(!isActive)
    }
}

/// Quick-start tips in the toolbar status popover, leaving the media full height.
struct SessionReviewStatus: View {
    @ObservedObject var store: SessionStore
    @AppStorage("louppe.showQuickStart") private var showQuickStart = true
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if showQuickStart {
                Text(L10n.text("Use Yes and No to decide, and navigation controls to browse. ⌘Z undoes your last action. Decisions save automatically; No leaves files in place."))
                    .font(.callout)
                Button(L10n.text("Dismiss tips")) {
                    showQuickStart = false
                }
                .help(L10n.text("Hide this tip. See Help > Louppe Help for shortcuts."))
            }
        }
        .padding(14)
        .frame(width: 320, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }
}
