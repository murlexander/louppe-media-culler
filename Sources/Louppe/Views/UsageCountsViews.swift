import SwiftUI

enum UsageCountsText {
    /// Settings' footer: everything that is sent, and what is not.
    static var description: String {
        L10n.paragraph(L10n.text("Sharing sends six anonymous counts to Louppe, once each: that you chose Share, your first Yes or No, a Yes or No on a later day within 30 days, your first finished job, such as Copy or Clean Up, and your first use of a camera or card and of Apple Photos. Each includes only the week and whether you got Louppe from the App Store or as a download. Louppe sends no files or IDs."))
    }

    /// Under the question in Welcome's panel. Its bracketed phrase links to the
    /// privacy page, which lists each count; Settings' footer says the same.
    static var detail: AttributedString {
        linked(L10n.paragraph(L10n.text("Six counts, each sent once, with no files or IDs. You can change this in Settings. [What’s sent]")),
               to: AppBuildInfo.usageCountsPrivacyURL(language: L10n.language))
    }

    /// `"Text [label] text"` with `label` as an underlined link in the text
    /// color (purple stays off links). Text without a bracketed phrase stays
    /// plain, so a damaged translation still reads.
    static func linked(_ text: String, to url: URL) -> AttributedString {
        guard let open = text.firstIndex(of: "["),
              let close = text[open...].firstIndex(of: "]") else { return AttributedString(text) }
        // No-break spaces keep the short label on one line.
        var link = AttributedString(text[text.index(after: open)..<close].replacingOccurrences(of: " ", with: "\u{00A0}"))
        link.link = url
        link.underlineStyle = .single
        link.foregroundColor = .primary
        return AttributedString(text[..<open]) + link + AttributedString(text[text.index(after: close)...])
    }
}

/// Shows its content while Welcome still has the usage-counts question to ask:
/// until it is answered here or in Settings, and not in a launch that already
/// asked for something else.
struct UsageCountsConsentGate<Content: View>: View {
    @ObservedObject var usageCounts: UsageCounts
    @ObservedObject var asks: SupportAsks
    @ViewBuilder let content: () -> Content

    var body: some View {
        if usageCounts.needsConsentChoice, asks.allows(.usageCountsConsent) { content() }
    }
}

/// Welcome's one-time choice in the shared floating panel, centered at the
/// bottom of the window and clear of Help beside it. Nothing else is blocked
/// while it waits.
struct UsageCountsConsentPanel: View {
    let choose: (UsageCountsConsent) -> Void

    var body: some View {
        FloatingStatusPanel {
            // One line in every language; Portuguese shrinks slightly to fit.
            FloatingStatusPanelTitle(text: L10n.paragraph(L10n.text("Share anonymous stats with Louppe?")))
                .lineLimit(1)
                .minimumScaleFactor(0.9)
            Text(UsageCountsText.detail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            // Equal weight: neither is the default or purple-filled.
            HStack(spacing: 8) {
                Button(L10n.text("Share")) { choose(.share) }
                Button(L10n.text("Don’t Share")) { choose(.dontShare) }
            }
            .buttonStyle(.bordered)
            .padding(.top, 4)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("louppe.welcome.usageCounts")
    }
}

/// Settings' matching switch: off until Share. Turning it off stops sending;
/// turning it on is the same as Share.
struct UsageCountsSettingsSection: View {
    @ObservedObject var usageCounts: UsageCounts

    var body: some View {
        Section {
            Toggle(L10n.text("Share anonymous stats"), isOn: Binding(
                get: { usageCounts.consent == .share },
                set: { usageCounts.choose($0 ? .share : .dontShare) }))
                .accessibilityIdentifier("louppe.settings.usageCounts")
        } header: {
            Text(L10n.text("Usage stats"))
        } footer: {
            Text(UsageCountsText.description)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
