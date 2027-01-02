import AppKit
import SwiftUI

extension SessionView {
    func handleKey(
        _ event: NSEvent,
        context: SessionKeyRoutingContext,
        shortcutPreferences: ReviewShortcutPreferences? = nil,
        commandShortcutPreferences: CommandShortcutPreferences? = nil
    ) -> Bool {
        guard context.sessionOwnsEvent,
              !context.hasModalPresentation,
              !store.isSessionCommandPresentationActive
        else {
            return false
        }
        let openingState: OpeningSessionState?
        switch store.phase {
        case .ready: openingState = nil
        case .scanning:
            guard let opening else { return false }
            openingState = opening
        case .welcome: return false
        }

        // With macOS Keyboard Navigation enabled, the first Tab must enter
        // the native key-view loop even before a control owns focus.
        if event.keyCode == 48, context.isKeyboardNavigationEnabled { return false }

        // A text editor keeps every key, standard Command shortcuts included.
        guard context.acceptsReviewShortcuts else { return false }

        var modifiers = normalizedShortcutModifiers(for: event)
        // Caps Lock can be VoiceOver's command modifier.
        if !context.isVoiceOverEnabled {
            modifiers.remove(.capsLock)
        }
        // Shift is accepted for letter shortcuts so an uppercase F/D/G still
        // works, but Shift-Tab and Shift-arrow belong to native focus and
        // selection navigation rather than changing the photo session.
        let acceptsReviewModifiers = modifiers.isSubset(of: .shift)
        let acceptsNavigationModifiers = modifiers.isEmpty

        let shortcut = (shortcutPreferences ?? shortcuts).match(
            for: event, context: reviewShortcutContext
        )

        // Esc closes a result panel before it means anything else.
        if event.keyCode == 53, store.hasStatusNotice, !store.isProgressFlowLocking, acceptsNavigationModifiers {
            store.dismissStatusNotice()
            return true
        }

        if let openingState {
            return handleOpeningKey(
                event, opening: openingState, context: context, shortcut: shortcut,
                acceptsReviewModifiers: acceptsReviewModifiers,
                acceptsNavigationModifiers: acceptsNavigationModifiers
            )
        }

        if store.isFileOperationRunning {
            guard acceptsReviewModifiers else { return false }
            guard let shortcut, shortcut.action.isSafeDuringFileOperation else { return false }
            if shortcut.requiresNavigationFocus {
                guard context.acceptsNavigationShortcuts,
                      acceptsNavigationModifiers else { return false }
            }
            return performReviewShortcut(shortcut.action)
        }

        if modifiers == [.command] || modifiers == [.command, .shift],
           let action = (commandShortcutPreferences ?? commandShortcuts).match(for: event, context: reviewShortcutContext),
           action.isEditable {
            switch action {
            case .export:
                guard store.canExport else { return false }
                store.presentExport()
                return true
            case .commandPalette:
                store.presentActionPalette()
                return store.isActionPalettePresented
            case .enclosingFolder:
                return store.selectEnclosingArchiveFolder()
            case .rescan:
                store.rescan()
                return true
            default: break
            }
        }

        // ⌘+ / ⌘− resize the Grid view.
        if modifiers == [.command], store.viewMode == .grid {
            switch event.charactersIgnoringModifiers {
            case "=", "+": store.zoomGrid(larger: true); return true
            case "-": store.zoomGrid(larger: false); return true
            default: break
            }
        }
        if modifiers == [.command, .shift], store.viewMode == .grid, event.characters == "+" {
            store.zoomGrid(larger: true)
            return true
        }

        // ⌘+ / ⌘− zoom the map.
        if store.viewMode == .map, let canvas = store.mapReview.canvas,
           modifiers == [.command] || modifiers == [.command, .shift] {
            switch event.charactersIgnoringModifiers {
            case "=", "+": canvas.zoom(larger: true); return true
            case "-": canvas.zoom(larger: false); return true
            default: break
            }
        }

        // These menu-equivalent actions stay here rather than on global menu
        // key equivalents so another window or a focused editor owns its keys.
        if modifiers == [.command] {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "f": store.presentFilterSearch(); return true
            case "z": store.undo(); return true
            case "a": store.selectAllVisible(); return true
            default: break
            }
        }

        // ⌘⌫ trashes without a dialog, like Finder; ⌘Z brings everything back.
        if modifiers == [.command], event.keyCode == 51 {
            guard store.canCleanUp, store.hasCleanUpTargets(for: .selection) else {
                return false
            }
            // Undo can't bring a photo back to a camera or to Apple Photos, so ask first there.
            if store.camera == nil, store.photosBatch == nil { store.performCleanUp(.selection) } else { store.requestCleanUp(.selection) }
            return true
        }

        // ⌘⇧← / ⌘⇧→ — select everything up to the first / last photo.
        if context.acceptsNavigationShortcuts,
           modifiers == [.command, .shift] {
            switch event.keyCode {
            case 123: store.selectToEdge(forward: false); return true   // ⌘⇧←
            case 124: store.selectToEdge(forward: true); return true    // ⌘⇧→
            default: break
            }
        }

        // ⌘← / ⌘→: slower or faster media; on a photo, the item beside it. Native
        // AVKit controls keep the same keys while they have focus.
        if context.acceptsNavigationShortcuts,
           modifiers == [.command] {
            switch event.keyCode {
            case 123:
                if !store.adjustCurrentPlayableMediaPlaybackRate(forward: false) { store.goPrevious() }
                return true
            case 124:
                if !store.adjustCurrentPlayableMediaPlaybackRate(forward: true) { store.goNext() }
                return true
            default: break
            }
        }

        // ⇧← / ⇧→ seek further, but only in a video: elsewhere they extend the selection.
        if context.acceptsNavigationShortcuts,
           modifiers == [.shift],
           store.canSeekCurrentVideo {
            switch event.keyCode {
            case 123: store.seekCurrentVideo(by: -5); return true       // ⇧←
            case 124: store.seekCurrentVideo(by: 5); return true        // ⇧→
            default: break
            }
        }

        if event.keyCode == 53 {                              // Esc: drop the selection
            guard context.acceptsNavigationShortcuts,
                  acceptsNavigationModifiers else { return false }
            guard !store.selectedIndices.isEmpty else { return false }
            store.clearSelection()
            return true
        }

        // Return opens the map's current item in Gallery. Before "Show Map" it
        // belongs to that button.
        if event.keyCode == 36 || event.keyCode == 76, store.viewMode == .map {
            guard context.acceptsNavigationShortcuts, acceptsNavigationModifiers,
                  store.mapReview.canvas != nil, store.currentItem != nil else { return false }
            store.openInGalleryFromMap()
            return true
        }

        // Native controls keep arrows, Space and Tab; review letters still work
        // after a button or slider took the focus.
        guard acceptsReviewModifiers, let shortcut else { return false }
        if shortcut.requiresNavigationFocus {
            guard context.acceptsNavigationShortcuts,
                  acceptsNavigationModifiers else { return false }
        }
        // A held decision key must never toggle back or mark the items it
        // advances onto: consume its auto-repeat without any change.
        if event.isARepeat, shortcut.action == .yes || shortcut.action == .no { return true }
        return performReviewShortcut(shortcut.action)
    }

    /// Only navigation, the view switch, Browser, Info and Esc work before Ready.
    private func handleOpeningKey(
        _ event: NSEvent,
        opening: OpeningSessionState,
        context: SessionKeyRoutingContext,
        shortcut: ReviewShortcutMatch?,
        acceptsReviewModifiers: Bool,
        acceptsNavigationModifiers: Bool
    ) -> Bool {
        guard acceptsReviewModifiers else { return false }
        if event.keyCode == 53 {                              // Esc: selection, then Cancel
            guard context.acceptsNavigationShortcuts,
                  acceptsNavigationModifiers else { return false }
            if !opening.clearSelection() { store.cancelScan() }
            return true
        }
        guard let shortcut else { return false }
        if shortcut.requiresNavigationFocus {
            guard context.acceptsNavigationShortcuts,
                  acceptsNavigationModifiers else { return false }
        }
        switch shortcut.action {
        case .previous: opening.moveCurrent(by: -1)
        case .next: opening.moveCurrent(by: 1)
        case .previousRow: opening.moveVertically(by: -1)
        case .nextRow: opening.moveVertically(by: 1)
        case .grid: opening.toggleViewMode()
        case .map: opening.toggleMap()
        case .browser:
            // A remembered folder opens with Ready's Folders pane; there is
            // no Browser to show until Ready.
            guard opening.scope == nil else { return false }
            withAnimation(reduceMotion ? nil : .default) { store.toggleOpeningBrowser() }
        case .folders:
            guard opening.scope != nil else { return false }
            withAnimation(reduceMotion ? nil : .default) { store.toggleOpeningBrowser() }
        case .info:
            store.showMetadataPanel.toggle()
        default: return false
        }
        return true
    }

    private func performReviewShortcut(_ shortcut: ReviewShortcutAction) -> Bool {
        // Nothing on the map to mark, as before "Show Map": beep.
        if store.viewMode == .map, !store.canRateSelection,
           [.yes, .no, .clearStars, .oneStar, .twoStars, .threeStars, .fourStars, .fiveStars].contains(shortcut) { return false }
        switch shortcut {
        case .yes: store.rate(.yes); return true
        case .no: store.rate(.no); return true
        case .previous: store.goPrevious(); return true
        case .next: store.goNext(); return true
        // The map has no rows: ↑ and ↓ follow the same order as ← and →.
        case .previousRow: store.viewMode == .map ? store.goPrevious() : store.goVertical(-1); return true
        case .nextRow: store.viewMode == .map ? store.goNext() : store.goVertical(1); return true
        // Until an Apple Photos video is loaded there is nothing to seek in.
        case .seekBackward:
            if store.canSeekCurrentVideo { store.seekCurrentVideo(by: -0.5) } else { store.goPrevious() }
            return true
        case .seekForward:
            if store.canSeekCurrentVideo { store.seekCurrentVideo(by: 0.5) } else { store.goNext() }
            return true
        case .playPause:
            // Nothing plays inside a pin.
            if store.viewMode == .map, store.canToggleCurrentPlayableMedia { store.openInGalleryFromMap() }
            return store.toggleCurrentPlayableMedia()
        case .browser:
            withAnimation(reduceMotion ? nil : .default) { store.toggleArchiveBrowser() }
            return true
        case .folders:
            guard store.hasArchiveFolders else { return false }
            withAnimation(reduceMotion ? nil : .default) { store.toggleArchiveFolders() }
            return true
        case .previousFolder: return store.selectPreviousArchiveFolder()
        case .nextFolder: return store.selectNextArchiveFolder()
        case .info: store.showMetadataPanel.toggle(); return true
        case .clipping: return store.toggleClippingWarnings()
        case .focusPeaking: return store.toggleFocusPeaking()
        case .grid: store.toggleViewMode(); return true
        case .map: store.toggleMap(); return true
        case .export:
            guard store.canExport else { return false }
            store.presentExport()
            return true
        case .clear: store.requestClearAllRatings(); return true
        case .undo: store.undo(); return true
        case .actualSize:
            guard store.viewMode == .gallery else { return false }
            store.toggleZoom(.actual)
            return true
        case .phoneSize:
            guard store.viewMode == .gallery else { return false }
            store.toggleZoom(.small)
            return true
        case .clearStars: store.setStarRating(nil); return true
        case .oneStar: store.setStarRating(.one); return true
        case .twoStars: store.setStarRating(.two); return true
        case .threeStars: store.setStarRating(.three); return true
        case .fourStars: store.setStarRating(.four); return true
        case .fiveStars: store.setStarRating(.five); return true
        }
    }

    private func normalizedShortcutModifiers(
        for event: NSEvent
    ) -> NSEvent.ModifierFlags {
        // AppKit marks ordinary arrow keys as both Numeric Pad and Function.
        let meaningfulMask: NSEvent.ModifierFlags = [
            .capsLock,
            .shift,
            .control,
            .option,
            .command,
            .numericPad,
            .help,
            .function,
        ]
        var modifiers = event.modifierFlags.intersection(meaningfulMask)
        if 123...126 ~= event.keyCode {
            modifiers.subtract([.numericPad, .function])
        }
        return modifiers
    }

    func liveKeyRoutingContext(
        for event: NSEvent,
        sessionWindow: NSWindow
    ) -> SessionKeyRoutingContext {
#if LOUPPE_TEST_SEAMS
        let keyWindow =
            SessionKeyMonitorTestProbe.keyWindowOverride ?? NSApp.keyWindow
#else
        let keyWindow = NSApp.keyWindow
#endif
        return SessionKeyRoutingContext(
            eventWindow: event.window,
            eventWindowNumber: event.windowNumber,
            sessionWindow: sessionWindow,
            keyWindow: keyWindow,
            modalWindow: NSApp.modalWindow,
            applicationIsActive: NSApp.isActive
        )
    }
}
