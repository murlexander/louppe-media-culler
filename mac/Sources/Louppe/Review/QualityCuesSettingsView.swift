import SwiftUI

struct CameraQualityWarningsSettingsView: View {
    @AppStorage(CameraQualityWarningPreferences.Keys.isEnabled)
    private var isEnabled = true
    @AppStorage(CameraQualityWarningPreferences.Keys.isHighISOEnabled)
    private var isHighISOEnabled = true
    @AppStorage(CameraQualityWarningPreferences.Keys.isSlowShutterEnabled)
    private var isSlowShutterEnabled = true
    @AppStorage(CameraQualityWarningPreferences.Keys.isHighlightClippingEnabled)
    private var isHighlightClippingEnabled = true
    @AppStorage(CameraQualityWarningPreferences.Keys.isShadowClippingEnabled)
    private var isShadowClippingEnabled = true
    @AppStorage(CameraQualityWarningPreferences.Keys.highISOThreshold)
    private var highISOThreshold = CameraQualityWarningPreferences.defaultHighISOThreshold
    @AppStorage(CameraQualityWarningPreferences.Keys.slowShutterThreshold)
    private var slowShutterThreshold = CameraQualityWarningPreferences.defaultSlowShutterThreshold
    @AppStorage(CameraQualityWarningPreferences.Keys.highlightPercentageThreshold)
    private var highlightPercentageThreshold = CameraQualityWarningPreferences.defaultClippingPercentageThreshold
    @AppStorage(CameraQualityWarningPreferences.Keys.shadowPercentageThreshold)
    private var shadowPercentageThreshold = CameraQualityWarningPreferences.defaultClippingPercentageThreshold
    @State private var highISOResetGeneration = 0
    @State private var slowShutterResetGeneration = 0
    @State private var highlightResetGeneration = 0
    @State private var shadowResetGeneration = 0

    var body: some View {
        Group {
            Section {
                Toggle(L10n.text("Show quality cues"), isOn: $isEnabled)
            } header: {
                Text(L10n.text("Quality Cues"))
            }

            Section {
                cueRow(L10n.text("High ISO"), isOn: $isHighISOEnabled, kind: .highISO, value: $highISOThreshold,
                       resetGeneration: $highISOResetGeneration, detail: L10n.text("ISO or above"),
                       defaultValue: CameraQualityWarningPreferences.defaultHighISOThreshold)
                cueRow(L10n.text("Slow shutter"), isOn: $isSlowShutterEnabled, kind: .slowShutter, value: $slowShutterThreshold,
                       resetGeneration: $slowShutterResetGeneration, detail: L10n.text("s or slower"),
                       defaultValue: CameraQualityWarningPreferences.defaultSlowShutterThreshold)
                cueRow(L10n.text("Near-white area"), isOn: $isHighlightClippingEnabled, kind: .clipping, value: $highlightPercentageThreshold,
                       resetGeneration: $highlightResetGeneration, detail: L10n.text("% or above"),
                       defaultValue: CameraQualityWarningPreferences.defaultClippingPercentageThreshold,
                       accessibilityName: L10n.text("Near-white area threshold in percent"))
                cueRow(L10n.text("Near-black area"), isOn: $isShadowClippingEnabled, kind: .clipping, value: $shadowPercentageThreshold,
                       resetGeneration: $shadowResetGeneration, detail: L10n.text("% or above"),
                       defaultValue: CameraQualityWarningPreferences.defaultClippingPercentageThreshold,
                       accessibilityName: L10n.text("Near-black area threshold in percent"))
            }
            .disabled(!isEnabled)

        }
        .tint(Color.louppeAccent)
    }

    private func cueRow(_ title: String, isOn: Binding<Bool>, kind: CameraQualityThresholdInput, value: Binding<Double>,
                        resetGeneration: Binding<Int>, detail: String, defaultValue: Double,
                        accessibilityName: String? = nil) -> some View {
        HStack(spacing: 10) {
            Toggle(title, isOn: isOn)
                .toggleStyle(LouppeToggleStyle(.checkbox))
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: 148, alignment: .leading)
            CameraQualityThresholdField(kind: kind, value: value, resetGeneration: resetGeneration,
                                        accessibilityName: accessibilityName)
                .disabled(!isOn.wrappedValue)
            Text(detail)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            RoundAccessoryButton(symbol: "arrow.counterclockwise", title: L10n.text("Restore defaults for \(title)")) {
                resetGeneration.wrappedValue &+= 1
                value.wrappedValue = defaultValue
                isOn.wrappedValue = true
            }
            .help(L10n.text("Restore defaults for \(title)"))
        }
    }
}

struct CameraQualityThresholdField: View {
    let kind: CameraQualityThresholdInput
    @Binding var value: Double
    @Binding var resetGeneration: Int
    var accessibilityName: String? = nil
    @Environment(\.locale) private var locale
    @Environment(\.isEnabled) private var isEnabled
    @FocusState private var isFocused: Bool
    @State private var draft = ""
    @State private var hasEdits = false
    @State private var observedResetGeneration = 0

    var body: some View {
        TextField("", text: Binding(
            get: { draft },
            set: { draft = $0; hasEdits = true }
        ))
        .settingsNumericFieldAppearance()
        .labelsHidden()
        .focused($isFocused)
        .accessibilityLabel(accessibilityName ?? kind.accessibilityLabel)
        .help(kind.inputHelp)
        .onAppear { refreshDraft() }
        .onSubmit { commit() }
        .onDisappear { commit() }
        .onExitCommand { refreshDraft() }
        .onChange(of: isFocused) { _, focused in
            if !focused { commit() }
        }
        .onChange(of: isEnabled) { _, enabled in
            if !enabled { commit() }
        }
        .onChange(of: resetGeneration) { _, _ in refreshDraft() }
        .onChange(of: value) { _, _ in
            if !isFocused { refreshDraft() }
        }
        .onChange(of: locale) { _, _ in
            if !isFocused { refreshDraft() }
        }
    }

    private func commit() {
        guard observedResetGeneration == resetGeneration else {
            refreshDraft()
            return
        }
        guard hasEdits else { return }
        value = kind.committedValue(for: draft, previous: value, locale: locale)
        refreshDraft()
    }

    private func refreshDraft() {
        draft = kind.format(value, locale: locale)
        hasEdits = false
        observedResetGeneration = resetGeneration
    }
}
