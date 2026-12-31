import SwiftUI

enum HistogramAccessibility {
    static func value(analysis: HistogramAnalysis, source: HistogramAnalysisSource) -> String {
        let shadows = (analysis.shadowPercentage / 100).formatted(.percent.precision(.fractionLength(1)))
        let highlights = (analysis.highlightPercentage / 100).formatted(.percent.precision(.fractionLength(1)))
        return L10n.text("\(source.detailLabel). Near-black area: \(shadows). Near-white area: \(highlights).")
    }
}

/// Compact photo-only luminance inspection for the Info panel.
struct HistogramSection: View {
    @AppStorage(ReviewShortcutPreferences.preferenceKey) private var shortcutSettings = ""
    let item: PhotoItem
    let analysis: HistogramAnalysis?
    let source: HistogramAnalysisSource
    let loadFailed: Bool
    @ObservedObject var store: SessionStore

    private static let chartHeight: CGFloat = 88

    // Only RAW photos have two distinct histogram sources to identify.
    var sourceLabel: String? {
        item.isRaw && analysis != nil ? source.shortLabel : nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            // A header row keeps the overlay toggles off the chart's data,
            // matching the other captioned Info sections.
            DrawnOnce(store: store, look: HeaderLook(
                sourceLabel: sourceLabel, showsToggles: store.viewMode == .gallery,
                isPeakingOn: store.showFocusPeaking, isClippingOn: store.showClippingWarnings,
                canPeak: store.canToggleFocusPeaking, loadFailed: loadFailed,
                peakingHelp: help(for: .focusPeaking), clippingHelp: help(for: .clipping)
            )) { header($0) }
            .equatable()
            .frame(height: 16)
            // The targets' 4 points over the chart belong to the toggles.
            .zIndex(1)

            chart
                .frame(height: Self.chartHeight)
        }
        .frame(maxWidth: .infinity)
    }

    private struct HeaderLook: Equatable {
        let sourceLabel: String?, showsToggles: Bool
        let isPeakingOn: Bool, isClippingOn: Bool, canPeak: Bool, loadFailed: Bool
        let peakingHelp: String, clippingHelp: String
    }

    private func header(_ look: HeaderLook) -> some View {
        HStack(alignment: .center, spacing: 6) {
            Text(L10n.text("Histogram"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
            if let sourceLabel = look.sourceLabel {
                Text(sourceLabel)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            Spacer(minLength: 4)
            if look.showsToggles {
                HStack(spacing: 0) {
                    // Peaking measures the photo, not the histogram.
                    overlayToggle(
                        symbol: "dot.viewfinder", isOn: look.isPeakingOn,
                        label: L10n.text("Focus Peaking"), help: look.peakingHelp,
                        identifier: "histogram.focusPeaking"
                    ) { store.toggleFocusPeaking(announce: false) }
                        .disabled(!look.canPeak)
                    // Distinct from the half-filled "Mixed" decision symbol.
                    let clipping = overlayToggle(
                        symbol: "sun.max.trianglebadge.exclamationmark", isOn: look.isClippingOn,
                        label: L10n.text("Clipping Overlay"),
                        help: look.clippingHelp, identifier: "histogram.clipping"
                    ) { store.toggleClippingWarnings(announce: false) }
                    // A failed histogram offers no overlay but keeps the
                    // slot (no clicks, tooltip or VoiceOver element), so
                    // the peaking icon stays put between photos.
                    if look.loadFailed { clipping.hidden() } else { clipping }
                }
                // Full 36-point targets in a row that stays 16 points
                // high, so Info doesn't shift between Grid and Gallery.
                .padding(.vertical, -10)
                .padding(.trailing, -8)
            }
        }
    }

    /// The chart and the spinner both stay mounted: every step waits for a new
    /// histogram, and putting either in lays out all of Info.
    private var chart: some View {
        ZStack {
            if analysis == nil, loadFailed {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle")
                        .foregroundStyle(.secondary)
                    Text(L10n.text("Histogram unavailable"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityElement(children: .combine)
            } else {
                LuminanceHistogramView(analysis: analysis, source: source)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(L10n.text("Luminance histogram"))
                    .accessibilityValue(analysis.map { HistogramAccessibility.value(analysis: $0, source: source) } ?? "")
                    .accessibilityHidden(analysis == nil)
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .opacity(analysis == nil ? 1 : 0)
                    .accessibilityLabel(L10n.text("Calculating histogram"))
                    .accessibilityHidden(analysis != nil)
            }
        }
    }

    /// One overlay's native toggle: purple while its overlay is on. VoiceOver
    /// reads the toggle's own new value, so its action doesn't announce.
    private func overlayToggle(symbol: String, isOn: Bool, label: String, help: String, identifier: String,
                               action: @escaping () -> Void) -> some View {
        Toggle(isOn: Binding(get: { isOn }, set: { if $0 != isOn { action() } })) {
            Label {
                Text(label)
            } icon: {
                Image(systemName: symbol)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(isOn ? Color.louppeAccent : Color.secondary)
                    .frame(width: 36, height: 36)
                    .contentShape(Rectangle())
            }
        }
        .labelStyle(.iconOnly)
        .toggleStyle(.button)
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
        .help(help)
    }

    private func help(for action: ReviewShortcutAction) -> String {
        let context = ReviewShortcutContext(viewMode: store.viewMode, mediaKind: store.currentItem?.mediaKind,
                                            isPlayable: store.currentItem?.isPlayableMedia == true)
        let hint = ReviewShortcutPreferences.decode(shortcutSettings).hint(for: action, context: context)
        if action == .focusPeaking {
            return hint.isEmpty ? L10n.text("Show or hide focus peaking")
                : L10n.text("Show or hide focus peaking (\(hint))")
        }
        return hint.isEmpty ? L10n.text("Show or hide the red preview clipping overlay")
            : L10n.text("Show or hide the red preview clipping overlay (\(hint))")
    }

}

private struct LuminanceHistogramView: View {
    /// Nil draws nothing.
    let analysis: HistogramAnalysis?
    let source: HistogramAnalysisSource

    var body: some View {
        Canvas { context, size in
            guard let analysis, let maximum = analysis.bins.max(), maximum > 0 else {
                return
            }
            let binWidth = size.width / CGFloat(analysis.bins.count)
            var normalPath = Path()
            var warningPath = Path()
            for (index, count) in analysis.bins.enumerated() where count > 0 {
                let height = max(
                    CGFloat(count) / CGFloat(maximum) * size.height,
                    1
                )
                let rect = CGRect(
                    x: CGFloat(index) * binWidth,
                    y: size.height - height,
                    width: max(binWidth + 0.35, 0.5),
                    height: height
                )
                if index <= source.shadowBinUpperBound
                    || index >= source.highlightBinLowerBound {
                    warningPath.addRect(rect)
                } else {
                    normalPath.addRect(rect)
                }
            }
            context.fill(
                normalPath,
                with: .color(Color.secondary.opacity(0.55))
            )
            context.fill(
                warningPath,
                with: .color(Color.secondary.opacity(0.82))
            )
        }
    }
}
