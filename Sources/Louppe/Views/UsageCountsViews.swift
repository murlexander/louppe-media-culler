import SwiftUI

enum UsageCountsText {
    /// Exactly what is sent; shared by Welcome and Settings.
    static var description: String {
        L10n.text("Share three anonymous counts with Alex, each sent once: that you chose Share, your first Yes or No, and a Yes or No on a later day. Each includes only the week and whether you got Louppe from the App Store or as a download.")
    }
}

/// Welcome's one-time choice, in the place of the divider under the source
/// buttons: two equal buttons, nothing else blocked while it waits. Hidden
/// once answered here or in Settings, and in a launch that already asked
/// for something else.
struct UsageCountsConsentSlot: View {
    @ObservedObject var usageCounts: UsageCounts
    @ObservedObject var asks: SupportAsks
    /// Another banner already ends the source section.
    var showsDivider = true

    var body: some View {
        if usageCounts.needsConsentChoice, asks.allows(.usageCountsConsent) {
            StatusBanner(systemImage: "chart.bar", placement: .column) {
                Text(UsageCountsText.description)
            } actions: {
                // One row of natural-width, equal-weight buttons under the
                // message: neither is the default or purple.
                HStack(spacing: 8) {
                    Button(L10n.text("Share")) { usageCounts.choose(.share) }
                    Button(L10n.text("Don’t Share")) { usageCounts.choose(.dontShare) }
                }
                .fixedSize()
            }
            .accessibilityIdentifier("louppe.welcome.usageCounts")
            .onAppear { asks.didShow(.usageCountsConsent) }
        } else if showsDivider {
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
