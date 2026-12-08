import SwiftUI

enum UsageCountsText {
    /// Settings' footer: everything that is sent, and what is not.
    static var description: String {
        L10n.paragraph(L10n.text("Sharing sends Alex three anonymous counts, once each: that you chose Share, your first Yes or No, and a Yes or No on a later day within 30 days. Each includes only the week and whether you got Louppe from the App Store or as a download. Louppe sends no files or IDs."))
    }

    /// Welcome's short question. Its bracketed phrase links to the privacy
    /// page, which lists each count; Settings' footer says the same.
    static var question: AttributedString {
        linked(L10n.paragraph(L10n.text("Share three anonymous counts with Alex? Each is sent once, with no files or IDs. You can change this in Settings. [What’s sent]")),
               to: AppBuildInfo.usageCountsPrivacyURL(language: L10n.language))
    }

    /// `"Text [label] text"` with `label` as an underlined link in the text
    /// color (purple stays off links). Text without a bracketed phrase stays
    /// plain, so a damaged translation still reads.
    static func linked(_ text: String, to url: URL) -> AttributedString {
        guard let open = text.firstIndex(of: "["),
              let close = text[open...].firstIndex(of: "]") else { return AttributedString(text) }
        var link = AttributedString(text[text.index(after: open)..<close])
        link.link = url
        link.underlineStyle = .single
        link.foregroundColor = .primary
        return AttributedString(text[..<open]) + link + AttributedString(text[text.index(after: close)...])
    }
}

/// Welcome's one-time choice as a section between the source buttons and
/// Pinned folders, in that section's weight: a secondary heading with two
/// small equal buttons, then the question in secondary text. Nothing else is
/// blocked while it waits. Hidden once answered here or in Settings, and in a
/// launch that already asked for something else; then only the line that
/// ends the source section is left.
struct UsageCountsConsentSlot: View {
    @ObservedObject var usageCounts: UsageCounts
    @ObservedObject var asks: SupportAsks
    /// False when a banner above already ends the source section with a line.
    var showsDivider = true

    var body: some View {
        if showsDivider { Divider() }
        if usageCounts.needsConsentChoice, asks.allows(.usageCountsConsent) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text(L10n.text("Usage counts"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilitySortPriority(2)
                    Spacer(minLength: 0)
                    // Equal weight: neither is the default or purple-filled.
                    Button(L10n.text("Share")) { usageCounts.choose(.share) }
                    Button(L10n.text("Don’t Share")) { usageCounts.choose(.dontShare) }
                }
                .controlSize(.small)
                Text(UsageCountsText.question)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    // VoiceOver reads the question before its two answers.
                    .accessibilitySortPriority(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("louppe.welcome.usageCounts")
            .onAppear { asks.didShow(.usageCountsConsent) }
            Divider()
        }
    }
}

/// Settings' matching switch: off until Share. Turning it off stops sending;
/// turning it on is the same as Share.
struct UsageCountsSettingsSection: View {
    @ObservedObject var usageCounts: UsageCounts

    var body: some View {
        Section {
            Toggle(L10n.text("Share Anonymous Counts"), isOn: Binding(
                get: { usageCounts.consent == .share },
                set: { usageCounts.choose($0 ? .share : .dontShare) }))
                .accessibilityIdentifier("louppe.settings.usageCounts")
        } header: {
            Text(L10n.text("Usage counts"))
        } footer: {
            Text(UsageCountsText.description)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
