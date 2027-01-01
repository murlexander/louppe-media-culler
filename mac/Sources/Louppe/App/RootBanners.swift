import SwiftUI

struct FolderDropTargetOverlay: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 8)
            .strokeBorder(Color.louppeAccent, lineWidth: 3)
            .padding(4)
            .overlay {
                Label(L10n.text("Release to open in Louppe"), systemImage: "folder.badge.plus")
                    .font(.headline)
                    .padding(14)
                    .modifier(FloatingControlSurface(shape: RoundedRectangle(cornerRadius: 10), role: .panel))
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

struct InterruptedOperationRecoveryOverlay: View {
    @AccessibilityFocusState private var isAccessibilityFocused: Bool

    var body: some View {
        VStack(spacing: 12) {
            ProgressView()
                .controlSize(.large)
                .accessibilityLabel(L10n.text("Recovering interrupted files"))
            Text(L10n.text("Making interrupted file operations safe…"))
                .font(.headline)
            Text(L10n.text("Checking files before opening the folder."))
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .padding(28)
        .modifier(FloatingControlSurface(shape: RoundedRectangle(cornerRadius: 14), role: .panel))
        .shadow(radius: 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.opacity(0.18))
        .accessibilityElement(children: .combine)
        .accessibilityFocused($isAccessibilityFocused)
        .onAppear { isAccessibilityFocused = true }
    }
}

private struct RecoveryWarningBanner: View {
    let message: String
    let canRetry: Bool
    let retry: () -> Void
    let keepFilesAsTheyAre: () -> Void

    var body: some View {
        StatusBanner(
            systemImage: "exclamationmark.triangle.fill",
            emphasis: .warning,
            voiceOverLabel: L10n.text("Interrupted operation warning. \(message)"),
            focusOnAppear: true
        ) {
            Text(message)
        } actions: {
            Button(L10n.text("Keep Files As They Are"), action: keepFilesAsTheyAre)
                .disabled(!canRetry)
            Button(L10n.text("Retry Recovery"), action: retry)
                .disabled(!canRetry)
        }
    }
}

private struct PersistenceWarningBanner: View {
    let message: String
    let showsRetry: Bool
    let retry: () -> Void

    var body: some View {
        StatusBanner(
            systemImage: "exclamationmark.triangle.fill",
            emphasis: .warning,
            voiceOverLabel: L10n.text("Session save warning. \(message)"),
            focusOnAppear: true
        ) {
            Text(message)
        } actions: {
            if showsRetry {
                Button(L10n.text("Retry Saving"), action: retry)
            }
        }
    }
}

extension RootView {
    // MARK: - Banners

    var banners: some View {
        VStack(spacing: 0) {
            if let error = folderOpening.error {
                StatusBanner(
                    systemImage: "folder.badge.questionmark",
                    emphasis: .warning,
                    dismissal: .init(label: L10n.text("Dismiss"), action: { folderOpening.error = nil })
                ) {
                    Text(error)
                }
            }
            if store.recoveryNeedsAttention {
                RecoveryWarningBanner(
                    message: store.recoveryAttentionMessage
                        ?? L10n.text("Some interrupted files are still untouched."),
                    canRetry: store.canRetryInterruptedOperationRecovery,
                    retry: store.retryInterruptedOperationRecovery,
                    keepFilesAsTheyAre: store.keepInterruptedFilesAsTheyAre
                )
            }
            if case .ready = store.phase, !store.leftOut.isEmpty {
                LeftOutBanner(items: store.leftOut)
            }
            if case .ready = store.phase, store.isRefreshingCamera, let camera = store.camera {
                StatusBanner(systemImage: "camera") { Text(L10n.text("Reading what is on “\(camera.name)”…")) }
            } else if case .ready = store.phase, let notice = store.cameraNotice {
                StatusBanner(systemImage: "camera", emphasis: .warning) { Text(notice) }
            }
            if let notice = store.nestedSessionMergeNotice {
                StatusBanner(systemImage: "checkmark.circle",
                             dismissal: .init(label: L10n.text("Dismiss notification"),
                                              action: store.dismissNestedSessionMergeNotice)) {
                    Text(notice)
                }
            }
            if let warning = store.persistenceWarning {
                PersistenceWarningBanner(
                    message: warning,
                    showsRetry: store.canRetryPersistence,
                    retry: store.retryPersistence
                )
            }
        }
        .accessibilityHidden(store.isRecoveringInterruptedOperations || isProgressPanelShowing)
        .disabled(store.isProgressFlowLocking)
        .background {
            GeometryReader { geometry in
                Color.clear.preference(
                    key: WindowWarningSizeKey.self,
                    value: geometry.size
                )
            }
        }
    }
}
