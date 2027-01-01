import AppKit
import SwiftUI

enum MainWindowLayout: Equatable {
    case welcome
    case scanning
    case session

    var usesFullSizeContent: Bool { self != .session }

    var minimumContentSize: CGSize {
        switch self {
        case .welcome:
            return CGSize(width: 456, height: 180)
        case .scanning:
            return CGSize(width: 520, height: 520)
        case .session:
            return CGSize(width: 900, height: 600)
        }
    }

    func minimumContentSize(
        measuredWelcome: CGSize,
        warningHeight: CGFloat,
        availableContentSize: CGSize? = nil
    ) -> CGSize {
        let measured = self == .welcome ? measuredWelcome : .zero
        let requiredHeight = ceil(max(minimumContentSize.height, measured.height)
            + max(0, warningHeight))
        return CGSize(
            width: ceil(max(minimumContentSize.width, measured.width)),
            height: self == .welcome
                ? min(requiredHeight, availableContentSize?.height ?? requiredHeight)
                : requiredHeight
        )
    }

    func needsVerticalScrolling(
        measuredWelcome: CGSize,
        warningHeight: CGFloat,
        availableContentSize: CGSize?
    ) -> Bool {
        guard self == .welcome, let availableContentSize else { return false }
        return ceil(measuredWelcome.height + max(0, warningHeight))
            > availableContentSize.height
    }

    var preferredContentSize: CGSize {
        switch self {
        case .welcome:
            return minimumContentSize
        case .scanning:
            return CGSize(width: 560, height: 560)
        case .session:
            return CGSize(width: 1100, height: 700)
        }
    }
}

/// Keeps the one app window's size and content layout in step with the phase.
struct WindowContentLayout: NSViewRepresentable {
    let layout: MainWindowLayout
    /// Required usable area, excluding the native titlebar and toolbar.
    let minimumContentSize: CGSize
    /// A running job's lock disables the close button, so neither it nor ⌘W
    /// (`performClose`) closes the window mid-job.
    var locksClose = false
    var onAvailableContentSizeChange: (CGSize) -> Void = { _ in }

    func makeNSView(context: Context) -> Configurator { Configurator() }

    func updateNSView(_ view: Configurator, context: Context) {
        view.windowLayout = layout
        view.minimumContentSize = minimumContentSize
        view.locksClose = locksClose
        view.onAvailableContentSizeChange = onAvailableContentSizeChange
        view.apply()
    }

    final class Configurator: NSView {
        var windowLayout = MainWindowLayout.welcome
        var minimumContentSize = MainWindowLayout.welcome.minimumContentSize
        var locksClose = false
        private var appliedLayout: MainWindowLayout?
        private var hasPresentedSession = false
        private var sessionFrame: CGRect?
        private var hasManuallyResizedWelcome = false
        var onAvailableContentSizeChange: (CGSize) -> Void = { _ in }
        private var isApplying = false
        private var reportedAvailableContentSize: CGSize?
        private var shouldFitToCurrentScreen = false

        deinit { NotificationCenter.default.removeObserver(self) }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let notifications = NotificationCenter.default
            for name in [NSWindow.didChangeScreenNotification, NSApplication.didChangeScreenParametersNotification,
                         NSWindow.willStartLiveResizeNotification] {
                notifications.removeObserver(self, name: name, object: nil)
            }
            if let window {
                window.autorecalculatesKeyViewLoop = true
                notifications.addObserver(self, selector: #selector(screenChanged),
                                          name: NSWindow.didChangeScreenNotification, object: window)
                // The same NSScreen can change its resolution or arrangement.
                notifications.addObserver(self, selector: #selector(screenChanged),
                                          name: NSApplication.didChangeScreenParametersNotification, object: nil)
                notifications.addObserver(self, selector: #selector(liveResizeStarted),
                                          name: NSWindow.willStartLiveResizeNotification, object: window)
            }
            apply()
            // SwiftUI may install the native toolbar after attaching this
            // bridge. Recheck once then; later layout passes track its inset.
            DispatchQueue.main.async { [weak self] in self?.apply() }
        }

        override func layout() {
            super.layout()
            apply()
        }

        @objc private func screenChanged() {
            shouldFitToCurrentScreen = true
            apply()
        }

        @objc private func liveResizeStarted() {
            guard windowLayout == .welcome, appliedLayout == .welcome else { return }
            hasManuallyResizedWelcome = true
        }

        private func reportAvailableContentSize(_ size: CGSize) {
            guard size != reportedAvailableContentSize else { return }
            reportedAvailableContentSize = size
            // Defer SwiftUI state changes out of native layout; retain only
            // the newest display/toolbar measurement during reflow.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.reportedAvailableContentSize == size,
                      self.window != nil else { return }
                self.onAvailableContentSizeChange(size)
            }
        }

        func apply() {
            guard let window, !isApplying else { return }
            isApplying = true
            defer { isApplying = false }
            if let close = window.standardWindowButton(.closeButton), close.isEnabled == locksClose {
                close.isEnabled = !locksClose
            }
            // Full-screen geometry belongs to AppKit. Retain the phase so
            // replacing a folder cannot resize or leave the full-screen space.
            if window.styleMask.contains(.fullScreen) {
                appliedLayout = windowLayout
                hasPresentedSession = hasPresentedSession || windowLayout == .session
                return
            }
            let previousFrame = window.frame
            let changedPhase = appliedLayout != windowLayout
            if changedPhase {
                if appliedLayout == .session { sessionFrame = previousFrame }
                if windowLayout == .welcome { hasManuallyResizedWelcome = false }
            }
            let preservedFrame: CGRect? = hasPresentedSession && changedPhase
                ? (windowLayout == .session ? sessionFrame ?? previousFrame : previousFrame)
                : nil
            if window.styleMask.contains(.fullSizeContentView) != windowLayout.usesFullSizeContent {
                if windowLayout.usesFullSizeContent {
                    window.styleMask.insert(.fullSizeContentView)
                } else {
                    window.styleMask.remove(.fullSizeContentView)
                }
            }

            // An empty but visible native title still reserves about 160 points
            // of toolbar, pushing the principal item right and the last buttons
            // into the overflow menu in narrow windows.
            if window.titleVisibility != .hidden { window.titleVisibility = .hidden }

            let current = window.contentRect(forFrameRect: window.frame).size
            let usable = window.contentLayoutRect.size
            let covered = CGSize(
                width: max(0, current.width - usable.width),
                height: max(0, current.height - usable.height)
            )
            let available = window.screen.map {
                window.contentRect(forFrameRect: $0.visibleFrame).size
            }
            if let available {
                reportAvailableContentSize(CGSize(
                    width: max(1, available.width - covered.width),
                    height: max(1, available.height - covered.height)
                ))
            }
            let nativeMinimum = CGSize(
                width: minimumContentSize.width + covered.width,
                height: windowLayout == .welcome
                    ? min(minimumContentSize.height + covered.height,
                          available?.height ?? .greatestFiniteMagnitude)
                    : minimumContentSize.height + covered.height
            )
            window.contentMinSize = nativeMinimum

            appliedLayout = windowLayout
            var target = current
            if changedPhase {
                let preferred = CGSize(
                    width: windowLayout.preferredContentSize.width + covered.width,
                    height: windowLayout.preferredContentSize.height + covered.height
                )
                if windowLayout == .session && !hasPresentedSession {
                    target = available ?? preferred
                    hasPresentedSession = true
                } else {
                    // Switching full-size content changes the content rect.
                    // Convert the old frame using the new style to preserve
                    // the chosen review frame across new folders, even after
                    // Welcome temporarily uses a smaller window.
                    target = window.contentRect(forFrameRect: preservedFrame ?? previousFrame).size
                }
            }
            if windowLayout == .welcome && !hasManuallyResizedWelcome && !window.inLiveResize {
                // Keep fitting through deferred content measurement, toolbar
                // installation and native frame restoration. Only a real edge
                // drag opts out, for this presentation of Welcome.
                target = nativeMinimum
            }
            target.width = max(target.width, nativeMinimum.width)
            target.height = max(target.height, nativeMinimum.height)
            if windowLayout == .session, shouldFitToCurrentScreen, let available {
                target.width = max(available.width, nativeMinimum.width)
                target.height = max(available.height, nativeMinimum.height)
                shouldFitToCurrentScreen = false
            }
            if windowLayout == .welcome, let available {
                // Vertical overflow remains reachable through the welcome
                // scroll fallback. Width waits for the columns to reflow.
                target.height = min(target.height, available.height)
                if shouldFitToCurrentScreen, nativeMinimum.width <= available.width {
                    target.width = min(target.width, available.width)
                    shouldFitToCurrentScreen = false
                }
            }
            guard target != current || preservedFrame != nil else { return }
            if target != current { window.setContentSize(target) }
            // AppKit can shift the origin when toggling full-size content or
            // resizing content around a new titlebar. Restore the chosen
            // position even if the final content size already matches.
            if let preservedFrame {
                window.setFrameOrigin(preservedFrame.origin)
            }
            keepWindowOnScreen(window)
        }

        private func keepWindowOnScreen(_ window: NSWindow) {
            guard let visible = window.screen?.visibleFrame,
                  window.frame.width <= visible.width,
                  window.frame.height <= visible.height else { return }
            let origin = CGPoint(
                x: min(max(window.frame.minX, visible.minX), visible.maxX - window.frame.width),
                y: min(max(window.frame.minY, visible.minY), visible.maxY - window.frame.height)
            )
            if window.frame.origin != origin { window.setFrameOrigin(origin) }
        }
    }
}
