import AppKit
import AVFoundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
import XCTest
#if !APP_STORE
import Sparkle
#endif
@testable import Louppe

/// Named, disposable, opt-in layout captures. Entry point: Scripts/capture_ui.sh.
@MainActor
final class CaptureScenariosTests: XCTestCase {
    private struct Surface {
        let view: AnyView
        let size: CGSize
        var requiresToolbar = false
        var settingsTab: Int?
        /// Live only: the content is a sheet over the session
        /// (`Fixture.sheet`), presented once the window is up.
        var presentsSheet = false
    }

    private struct Scenario {
        let name: String
        let description: String
        let builder: @MainActor (Fixture) async throws -> Surface
    }

    // --list reads these literal name/description lines without compiling Swift.
    private static let registry: [Scenario] = [
        Scenario(name: "design-banner-dismissal", description: "Dismissible saved-decision banner with its restore action.") { fixture in
            fixture.dismissibleBanner(width: 900)
        },
        Scenario(name: "design-banner-dismissal-compact", description: "Dismissible banner with wrapping text and a stacked restore action.") { fixture in
            fixture.dismissibleBanner(width: 360)
        },
        Scenario(name: "session-grid-selection", description: "Inactive current and selected outlines in the production Grid.") { fixture in
            fixture.ready(mode: .grid)
            fixture.store.setIndex(0)
            fixture.store.setSelection([0, 1, 2])
            return Surface(view: AnyView(SessionView(store: fixture.store)), size: CGSize(width: 1280, height: 800), requiresToolbar: true)
        },
        Scenario(name: "design-actions-compact", description: "Shared warning and sheet actions with long Portuguese labels in a narrow layout.") { fixture in
            fixture.adaptiveActions(width: 400)
        },
        Scenario(name: "design-actions-wide", description: "The same warning and sheet actions with room for their horizontal layout.") { fixture in
            fixture.adaptiveActions(width: 900)
        },
        Scenario(name: "session-grid-ready", description: "Ready Grid session with toolbar, generated photos and fixture video.") { fixture in
            fixture.ready(mode: .grid)
            return Surface(view: AnyView(SessionView(store: fixture.store)), size: CGSize(width: 1280, height: 800), requiresToolbar: true)
        },
        Scenario(name: "session-gallery-ready", description: "Ready Gallery session with toolbar, Browser and Info.") { fixture in
            fixture.ready(mode: .gallery)
            return Surface(view: AnyView(SessionView(store: fixture.store)), size: CGSize(width: 1280, height: 800), requiresToolbar: true)
        },
        // Map view (Support/MapCapture.swift)
        Scenario(name: "session-map-trip", description: "Map fitted to a made-up trip: groups with counts, and items without a location.") { fixture in
            try fixture.map { _ in }
        },
        Scenario(name: "session-map-photo", description: "Map close to one stop with one current photo and its Info.") { fixture in
            try fixture.map { store in store.showMetadataPanel = true; store.setIndex(store.items.lastIndex { ($0.location?.latitude ?? 0) < -44.98 && ($0.location?.longitude ?? 180) < 169 } ?? 0) }
        },
        Scenario(name: "session-map-filter", description: "Map with the area filter in use and its photos selected.") { fixture in
            try fixture.map { _ in }
        },
        Scenario(name: "session-map-progress", description: "Map with groups in different states: all Yes, all No, partly marked, unmarked; two groups selected.") { fixture in
            try fixture.map { MapCapture.markSomeStops($0) }
        },
        Scenario(name: "session-map-none", description: "Map view of a folder where nothing saved a location.") { fixture in
            try fixture.map { store in store.items = store.items.filter { $0.location == nil }; store.rebuildDerivedDataForTesting(sourceFolder: fixture.media) }
        },
        Scenario(name: "session-map-offline", description: "Map without a connection: pins in their places and a notice.") { fixture in
            try fixture.map { store in _ = store.mapReview.canvas(for: store); store.mapReview.setOfflineForTesting(true) }
        },
        Scenario(name: "session-map-first-opening", description: "The map view before Show Map: nothing has been loaded.") { fixture in
            try fixture.map(asksFirst: true) { _ in }
        },
        Scenario(name: "session-map-narrow", description: "Map in the smallest window, with a shortened folder name.") { fixture in
            Surface(view: try fixture.map { _ in }.view, size: CGSize(width: 900, height: 640), requiresToolbar: true)
        },
        Scenario(name: "popover-filter-location", description: "Filter popover with the map's area filter in use.") { fixture in
            _ = try fixture.map { store in store.showOnly(GeoArea(south: -41.12, north: -40.76, west: 172.72, east: 173.2)) }
            return Surface(view: AnyView(FilterView(store: fixture.store)), size: CGSize(width: 340, height: 720))
        },
        // 1.15 drag-out, Open With, Maps
        Scenario(name: "session-gallery-exif", description: "Gallery Info for a disposable JPEG with camera EXIF and no GPS (pair with session-gallery-gps).") { fixture in
            try CaptureScenariosTests.rewriteFirstPhotoAsJPEG(fixture, gps: false)
            fixture.ready(mode: .gallery)
            return Surface(view: AnyView(SessionView(store: fixture.store)), size: CGSize(width: 1280, height: 800), requiresToolbar: true)
        },
        Scenario(name: "session-gallery-gps", description: "Gallery Info with a disposable GPS photo: Open in Maps below the GPS readout.") { fixture in
            try CaptureScenariosTests.rewriteFirstPhotoAsJPEG(fixture, gps: true)
            fixture.ready(mode: .gallery)
            return Surface(view: AnyView(SessionView(store: fixture.store)), size: CGSize(width: 1280, height: 800), requiresToolbar: true)
        },
        Scenario(name: "session-grid-open-with", description: "Grid selection with a RAW+JPEG pair for the tile Open With menu (live: right-click a selected tile).") { fixture in
            // Pair the second photo with a disposable RAW, so Open With and
            // drag-out carry both originals of that tile.
            let jpeg = fixture.items[1].primaryURL
            let raw = jpeg.deletingPathExtension().appendingPathExtension("CR3")
            try Data("Disposable RAW stand-in".utf8).write(to: raw)
            let second = fixture.items[1]
            fixture.items[1] = PhotoItem(id: raw.lastPathComponent, primaryURL: raw, pairedURL: jpeg,
                captureDate: second.captureDate, cameraModel: second.cameraModel, lensModel: second.lensModel,
                fileSize: second.fileSize, rating: second.rating)
            fixture.ready(mode: .grid)
            fixture.store.setIndex(0)
            fixture.store.setSelection([0, 1, 2])
            return Surface(view: AnyView(SessionView(store: fixture.store)), size: CGSize(width: 1280, height: 800), requiresToolbar: true)
        },
        // 1.15 focus peaking, beside the existing clipping overlay
        Scenario(name: "session-gallery-clipping", description: "Gallery with the X clipping overlay on a photo-like image with a sharp subject (pair with session-gallery-peaking).") { fixture in
            try CaptureScenariosTests.overlaySession(fixture, bright: false, clipping: true, peaking: false)
        },
        Scenario(name: "session-gallery-peaking", description: "Gallery with P focus peaking: the sharp subject is marked, the soft background stays clear.") { fixture in
            try CaptureScenariosTests.overlaySession(fixture, bright: false, clipping: false, peaking: true)
        },
        Scenario(name: "session-gallery-peaking-bright", description: "Focus peaking on a bright, high-key photo.") { fixture in
            try CaptureScenariosTests.overlaySession(fixture, bright: true, clipping: false, peaking: true)
        },
        Scenario(name: "session-gallery-peaking-clipping", description: "Clipping and focus peaking together: strokes over the red tint.") { fixture in
            try CaptureScenariosTests.overlaySession(fixture, bright: false, clipping: true, peaking: true)
        },
        Scenario(name: "session-gallery-peaking-colors", description: "Focus peaking on nine colour patches (grey, skins, lilac, magenta, sky, foliage, white, near-black): sharp line, 2-px checker, blurred line.") { fixture in
            try CaptureScenariosTests.colorPatchSession(fixture, actualSize: false)
        },
        Scenario(name: "session-gallery-peaking-colors-100", description: "The colour patches at 100%: tile strokes and keylines.") { fixture in
            try CaptureScenariosTests.colorPatchSession(fixture, actualSize: true)
        },
        Scenario(name: "session-gallery-peaking-large-tiff", description: "Focus peaking on a 4,096-pixel TIFF at Fit: strokes measured at the displayed size, not the decode size.") { fixture in
            try CaptureScenariosTests.overlaySession(fixture, bright: false, clipping: false, peaking: true, width: 4096, format: .tiff)
        },
        Scenario(name: "session-photos-timeout", description: "Playable disposable Photos original after a failed metadata scan.") { fixture in
            try await fixture.photosPortrait(scanFails: true)
        },
        Scenario(name: "session-photos-portrait", description: "Exact rotated Photos original through production acquisition and Gallery playback.") { fixture in
            try await fixture.photosPortrait()
        },
        Scenario(name: "session-photos-item-fit", description: "Apple Photos photo at Fit, like a file.") { fixture in
            try await fixture.photosItem(.fit)
        },
        Scenario(name: "session-photos-item-zoom-loading", description: "Apple Photos photo at 100% while its file downloads: the picture stands in.") { fixture in
            try await fixture.photosItem(.zoomLoading)
        },
        Scenario(name: "session-photos-item-zoom", description: "Apple Photos photo at 100% with its file loaded.") { fixture in
            try await fixture.photosItem(.zoom)
        },
        Scenario(name: "session-photos-item-icloud", description: "Apple Photos photo at 100%, in iCloud without the permission.") { fixture in
            try await fixture.photosItem(.zoomInICloud)
        },
        Scenario(name: "session-photos-item-icloud-narrow", description: "The same notice in the smallest window.") { fixture in
            try await fixture.photosItem(.zoomInICloud, size: CGSize(width: 900, height: 640))
        },
        Scenario(name: "session-photos-item-offline-narrow", description: "The longest notice: iCloud can't be reached, in the smallest window.") { fixture in
            try await fixture.photosItem(.offline, size: CGSize(width: 900, height: 640))
        },
        Scenario(name: "session-photos-item-icloud-missing", description: "Apple Photos photo that has no picture on this Mac, without the permission.") { fixture in
            try await fixture.photosItem(.missing)
        },
        Scenario(name: "session-photos-item-icloud-grid", description: "Grid tiles of Apple Photos items, every second one in iCloud without the permission.") { fixture in
            try await fixture.photosItem(.grid)
        },
        Scenario(name: "session-photos-item-video", description: "Apple Photos video: its still and Play.") { fixture in
            try await fixture.photosItem(.video)
        },
        Scenario(name: "session-photos-item-video-loading", description: "The same video while its file downloads.") { fixture in
            try await fixture.photosItem(.videoLoading)
        },
        Scenario(name: "session-gallery-video", description: "Landscape video in Gallery, paused at 0.5 s on a white frame: corner buttons and transport over a bright frame.") { fixture in
            try fixture.brightVideo()
        },
        Scenario(name: "session-gallery-video-info", description: "Info for a camera's movie with every row filled.") { fixture in
            try fixture.cameraMovie()
        },
        Scenario(name: "session-gallery-video-accessibility", description: "The paused white video with Reduce Transparency and Increase Contrast: opaque, outlined corner and transport surfaces.") { fixture in
            let surface = try fixture.brightVideo()
            return Surface(view: AnyView(surface.view
                .environment(\._accessibilityReduceTransparency, true)
                .environment(\._colorSchemeContrast, .increased)),
                           size: surface.size, requiresToolbar: surface.requiresToolbar)
        },
        Scenario(name: "transport-video-wide", description: "Video transport over a still photo, with room for every control.") { fixture in
            try fixture.videoTransport(width: 700)
        },
        Scenario(name: "transport-video-narrow", description: "The same video transport in a narrow Gallery.") { fixture in
            try fixture.videoTransport(width: 380)
        },
        Scenario(name: "zoom-loading-rtl-high-contrast", description: "Zoom control while the preview loads, right to left with Increase Contrast.") { fixture in
            fixture.ready(mode: .gallery)
            fixture.store.zoomToFit()
            if let revision = fixture.store.currentItem?.contentRevision {
                fixture.store.reportFittedPhotoZoomScale(0.45, revision: revision, mode: .fit)
                fixture.store.reportPhotoRepresentation(.loadingPreview, revision: revision)
            }
            return Surface(view: AnyView(PhotoZoomControl(store: fixture.store).padding(12)
                .environment(\.layoutDirection, .rightToLeft)
                .environment(\._colorSchemeContrast, .increased)), size: CGSize(width: 300, height: 80))
        },
        Scenario(name: "zoom-opaque", description: "The surface under the zoom control with Reduce Transparency and Increase Contrast.") { _ in
            Surface(view: AnyView(HStack {
                Button(L10n.text("Fit")) {}.buttonStyle(.borderless)
                Slider(value: .constant(0.5), in: 0...1).frame(width: 120)
            }.padding(12).modifier(FloatingControlSurface(shape: Capsule(), reduceTransparency: true, contrast: .increased))),
                    size: CGSize(width: 340, height: 100))
        },
        Scenario(name: "session-grid-filter-empty", description: "Grid when no file matches the filter.") { fixture in
            fixture.ready(mode: .grid)
            fixture.store.filter.searchText = "no matching file name"
            fixture.store.rebuildDerivedDataForTesting()
            return Surface(view: AnyView(SessionView(store: fixture.store)), size: CGSize(width: 1280, height: 800), requiresToolbar: true)
        },
        Scenario(name: "text-preview-largest", description: "A text document at the largest preview size.") { fixture in
            fixture.defaults.set(TextPreviewSize.largest.rawValue, forKey: TextPreviewSize.preferenceKey)
            return Surface(view: AnyView(NativeTextPreview(
                text: AttributedString("Document text at 200%.\nLong lines wrap inside the native text view."),
                filename: "Disposable document.txt")), size: CGSize(width: 500, height: 300))
        },
        Scenario(name: "action-palette", description: "The action palette in an inactive window.") { fixture in
            fixture.ready(mode: .gallery)
            return Surface(view: AnyView(ActionPaletteView(store: fixture.store)), size: CGSize(width: 560, height: 480))
        },
        Scenario(name: "action-palette-active", description: "The action palette with the highlight it has in an active window.") { fixture in
            fixture.ready(mode: .gallery)
            return Surface(view: AnyView(ActionPaletteView(store: fixture.store).environment(\.appearsActive, true)),
                           size: CGSize(width: 560, height: 480))
        },
        Scenario(name: "session-audio-fallback", description: "Default audio levels for an explicit fallback-track association.") { fixture in
            try await fixture.audioAlternatives(fallback: true)
        },
        Scenario(name: "session-audio-alternatives", description: "Gallery and Info for a disposable file with two alternative audio tracks.") { fixture in
            try await fixture.audioAlternatives()
        },
        Scenario(name: "session-search-stars", description: "Immediate star edit after search narrows the current photo and selection.") { fixture in
            fixture.ready(mode: .grid)
            fixture.store.setIndex(0)
            fixture.store.filter.searchText = "PHOTO_0003"
            fixture.store.setStarRating(.five)
            fixture.store.flushPendingFilter()
            return Surface(view: AnyView(SessionView(store: fixture.store)), size: CGSize(width: 1280, height: 800), requiresToolbar: true)
        },
        Scenario(name: "session-sorted-gallery", description: "Current item after reversing the review order.") { fixture in
            try fixture.sortedCollection(mode: .gallery, direction: .leftToRight)
        },
        Scenario(name: "session-sorted-gallery-rtl", description: "Current item after reversing the review order.") { fixture in
            try fixture.sortedCollection(mode: .gallery, direction: .rightToLeft)
        },
        Scenario(name: "session-gallery-filmstrip", description: "Browser with landscape, portrait, square and panorama photos, video and audio; portraits carry stars, a color label and a decision.") { fixture in
            try fixture.filmstrip(direction: .leftToRight)
        },
        Scenario(name: "session-gallery-filmstrip-rtl", description: "Browser with landscape, portrait, square and panorama photos, video and audio; portraits carry stars, a color label and a decision.") { fixture in
            try fixture.filmstrip(direction: .rightToLeft)
        },
        Scenario(name: "session-gallery-filmstrip-cues", description: "Browser with quality cues on: a 2:3 portrait with four cues, stars and a label, and an hour-long 9:16 video.") { fixture in
            try await fixture.filmstripWithCues(direction: .leftToRight)
        },
        Scenario(name: "session-gallery-filmstrip-cues-rtl", description: "Browser with quality cues on: a 2:3 portrait with four cues, stars and a label, and an hour-long 9:16 video.") { fixture in
            try await fixture.filmstripWithCues(direction: .rightToLeft)
        },
        Scenario(name: "session-gallery-filmstrip-differentiate", description: "Browser with Differentiate Without Color and cues on: color names, shortened beside narrow portraits.") { fixture in
            // Follows `capture_ui.sh --language`: Arabic mirrors the strip.
            let surface = try await fixture.filmstripWithCues(direction: L10n.isRightToLeft ? .rightToLeft : .leftToRight)
            return Surface(view: AnyView(surface.view.environment(\._accessibilityDifferentiateWithoutColor, true)),
                           size: surface.size, requiresToolbar: surface.requiresToolbar)
        },
        Scenario(name: "session-gallery-filmstrip-phone-cues", description: "Browser strip of 9:16 phone photos with stars and labels, alternating two cues and none: badges keep one side.") { fixture in
            try await fixture.phoneStrip(direction: .leftToRight)
        },
        Scenario(name: "session-gallery-filmstrip-phone-cues-rtl", description: "Browser strip of 9:16 phone photos with stars and labels, alternating two cues and none: badges keep one side.") { fixture in
            try await fixture.phoneStrip(direction: .rightToLeft)
        },
        Scenario(name: "session-grid-filmstrip-cues", description: "Grid two size steps down with quality cues on: four cues on a 2:3 portrait.") { fixture in
            try await fixture.filmstripWithCues(direction: .leftToRight, mode: .grid)
        },
        Scenario(name: "session-grid-filmstrip-cues-rtl", description: "Grid two size steps down with quality cues on: four cues on a 2:3 portrait.") { fixture in
            try await fixture.filmstripWithCues(direction: .rightToLeft, mode: .grid)
        },
        Scenario(name: "session-grid-filmstrip-differentiate", description: "Grid two size steps down with Differentiate Without Color and cues on: color names keep a non-color cue on narrow portraits.") { fixture in
            // Follows `capture_ui.sh --language`: Arabic mirrors the Grid.
            let surface = try await fixture.filmstripWithCues(direction: L10n.isRightToLeft ? .rightToLeft : .leftToRight, mode: .grid)
            return Surface(view: AnyView(surface.view.environment(\._accessibilityDifferentiateWithoutColor, true)),
                           size: surface.size, requiresToolbar: surface.requiresToolbar)
        },
        Scenario(name: "session-grid-filmstrip", description: "Grid two size steps down with the filmstrip's narrow portraits: badges stack down the leading edge where one row doesn't fit.") { fixture in
            try fixture.filmstrip(direction: .leftToRight, mode: .grid)
        },
        Scenario(name: "session-grid-filmstrip-rtl", description: "Grid two size steps down with the filmstrip's narrow portraits: badges stack down the leading edge where one row doesn't fit.") { fixture in
            try fixture.filmstrip(direction: .rightToLeft, mode: .grid)
        },
        Scenario(name: "session-grid-filmstrip-default", description: "Grid at the default size with the filmstrip's shapes and a white video frame under Play.") { fixture in
            try fixture.filmstrip(direction: .leftToRight, mode: .grid, gridSizeSteps: 0, whiteVideo: true)
        },
        Scenario(name: "session-grid-filmstrip-default-rtl", description: "Grid at the default size with the filmstrip's shapes and a white video frame under Play.") { fixture in
            try fixture.filmstrip(direction: .rightToLeft, mode: .grid, gridSizeSteps: 0, whiteVideo: true)
        },
        Scenario(name: "session-grid-filmstrip-minimum", description: "Grid at its 90-point minimum with quality cues on: the filmstrip's shapes, an hour-long 9:16 video and audio.") { fixture in
            let surface = try await fixture.filmstripWithCues(direction: .leftToRight, mode: .grid)
            fixture.store.gridThumbSize = 90
            return surface
        },
        Scenario(name: "session-grid-filmstrip-minimum-rtl", description: "Grid at its 90-point minimum with quality cues on: the filmstrip's shapes, an hour-long 9:16 video and audio.") { fixture in
            let surface = try await fixture.filmstripWithCues(direction: .rightToLeft, mode: .grid)
            fixture.store.gridThumbSize = 90
            return surface
        },
        Scenario(name: "session-sorted-grid", description: "Current item after reversing the review order.") { fixture in
            try fixture.sortedCollection(mode: .grid, direction: .leftToRight)
        },
        Scenario(name: "session-sorted-grid-rtl", description: "Current item after reversing the review order.") { fixture in
            try fixture.sortedCollection(mode: .grid, direction: .rightToLeft)
        },
        Scenario(name: "welcome-recent", description: "Welcome with recent disposable folders and no connected drives.") { try $0.welcome(recent: true, drives: false) },
        Scenario(name: "welcome-drives", description: "Welcome with synthetic connected drives and no recent folders.") { try $0.welcome(recent: false, drives: true) },
        Scenario(name: "welcome-both", description: "Welcome with recent folders and synthetic connected drives.") { try $0.welcome(recent: true, drives: true) },
        Scenario(name: "welcome-camera", description: "Welcome with a connected camera above the drives, beside recent folders.") {
            try $0.welcome(recent: true, drives: true, camera: true)
        },
        Scenario(name: "welcome-camera-only", description: "Welcome with a camera on a slow connection and nothing else.") {
            try $0.welcome(recent: false, drives: false, camera: true)
        },
        Scenario(name: "welcome-camera-unopened", description: "Welcome after a camera didn't open.") { fixture in
            fixture.store.cameraOpening.notice = L10n.text("“\("X-T50")” didn’t open. \(CameraError.disconnected.localizedDescription)")
            return try fixture.welcome(recent: true, drives: true)
        },
        Scenario(name: "panel-camera-opening", description: "Opening a camera in the progress panel over Welcome.") { fixture in
            fixture.store.announce = { _ in }
            fixture.store.progressPanelMountDelay = .zero
            _ = try fixture.welcome(recent: true, drives: true)
            fixture.store.cameraOpening.showForTesting(name: "X-T50", found: 1284)
            fixture.store.beginProgressFlow(.cameraOpening, origin: .command)
            return Surface(view: AnyView(RootView(store: fixture.store)), size: CGSize(width: 760, height: 600), requiresToolbar: true)
        },
        Scenario(name: "welcome-empty", description: "Welcome with no recent folders, pins or connected drives.") { try $0.welcome(recent: false, drives: false) },
        Scenario(name: "welcome-warning", description: "Welcome with a folder-opening warning above recent folders and drives.") { fixture in
            fixture.store.scanError = "Louppe couldn't open this folder. Check that the drive is connected and try again."
            return try fixture.welcome(recent: true, drives: true)
        },
        Scenario(name: "welcome-usage-counts", description: "Welcome's one-time usage-counts panel over the bottom of the window, with recent folders (pair with welcome-recent).") { fixture in
            fixture.store.usageCounts.prepareForLaunch { false }
            return try fixture.welcome(recent: true, drives: false)
        },
        Scenario(name: "welcome-usage-counts-fitted", description: "The usage-counts panel in Welcome's narrow fitted window, beside Help and clear of the last folder.") { fixture in
            fixture.store.usageCounts.prepareForLaunch { false }
            return Surface(view: try fixture.welcome(recent: true, drives: false).view, size: CGSize(width: 456, height: 550))
        },
        Scenario(name: "settings-usage-counts", description: "Settings' Share anonymous stats switch, off, with what it sends.") { fixture in
            Surface(view: AnyView(LouppeSettingsForm { UsageCountsSettingsSection(usageCounts: fixture.store.usageCounts) }
                        .toggleStyle(LouppeToggleStyle()).frame(width: 620, height: 220)),
                    size: CGSize(width: 620, height: 220))
        },
        Scenario(name: "settings-general", description: "Native Settings window on its General page (scrollable content starts at top).") { fixture in
            Surface(view: fixture.settings(), size: CGSize(width: 620, height: 600), settingsTab: 0)
        },
        Scenario(name: "settings-general-appearance", description: "General scrolled to Appearance: the accent color well and its Reset.") { fixture in
            Surface(view: fixture.settings(), size: CGSize(width: 620, height: 600), settingsTab: 0)
        },
        Scenario(name: "settings-review", description: "General's review settings on their own.") { _ in
            Surface(view: AnyView(LouppeSettingsForm { ReviewPreferencesSettingsView() }), size: CGSize(width: 620, height: 600))
        },
        Scenario(name: "settings-quality-cues", description: "Quality cue settings and the Get Started section.") { _ in
            Surface(view: AnyView(LouppeSettingsForm {
                CameraQualityWarningsSettingsView()
                LouppeGetStartedSettingsView { _ in }
            }), size: CGSize(width: 620, height: 600))
        },
        Scenario(name: "settings-shortcuts", description: "Native Settings window on its Keyboard shortcuts page.") { fixture in
            Surface(view: fixture.settings(), size: CGSize(width: 620, height: 600), settingsTab: 1)
        },
        Scenario(name: "settings-permissions", description: "Native Settings window on its Permissions page.") { fixture in
            fixture.store.allowPhotosDownloads()
            return Surface(view: fixture.settings(), size: CGSize(width: 620, height: 600), settingsTab: 2)
        },
        Scenario(name: "settings-permissions-not-allowed", description: "Permissions without access to Photos and with iCloud downloads off.") { fixture in
            await fixture.denyPhotos()
            return Surface(view: fixture.settings(), size: CGSize(width: 620, height: 600), settingsTab: 2)
        },
        Scenario(name: "settings-shortcuts-free-key", description: "Keyboard shortcuts with a free key chosen: its row offers Assign.") { _ in
            Surface(view: AnyView(LouppeSettingsForm { ReviewShortcutsSettingsView(selectedKey: 16) }),
                    size: CGSize(width: 620, height: 600))
        },
        Scenario(name: "settings-shortcuts-used-key", description: "Keyboard shortcuts with a used key chosen: the editor lists its actions.") { _ in
            Surface(view: AnyView(LouppeSettingsForm { ReviewShortcutsSettingsView(selectedKey: 14) }),
                    size: CGSize(width: 620, height: 600))
        },
        Scenario(name: "popover-filter", description: "Production Filter popover content over disposable session data.") { fixture in
            fixture.ready(mode: .grid)
            return Surface(view: AnyView(FilterView(store: fixture.store)), size: CGSize(width: 340, height: 560))
        },
        Scenario(name: "popover-filter-rtl", description: "Production Filter popover content over disposable session data.") { fixture in
            fixture.ready(mode: .grid)
            return Surface(view: AnyView(FilterView(store: fixture.store).environment(\.layoutDirection, .rightToLeft)),
                           size: CGSize(width: 340, height: 560))
        },
        Scenario(name: "filter-rtl-high-contrast", description: "Filter popover content, right to left with Increase Contrast.") { fixture in
            fixture.ready(mode: .grid)
            return Surface(view: AnyView(FilterView(store: fixture.store)
                .environment(\.layoutDirection, .rightToLeft)
                .environment(\._colorSchemeContrast, .increased)), size: CGSize(width: 340, height: 560))
        },
        Scenario(name: "popover-sort", description: "Production Sort popover content over disposable session data.") { fixture in
            fixture.ready(mode: .grid)
            return Surface(view: AnyView(SortView(store: fixture.store)), size: CGSize(width: 340, height: 480))
        },
        Scenario(name: "session-opening", description: "Deterministic read-only opening session with partially ready metadata and toolbar.") { fixture in
            let inventory = fixture.items.map { item in
                PhotoItem(primaryFile: PhotoFile(id: item.id, url: item.primaryURL,
                    captureDate: nil, cameraModel: nil, lensModel: nil,
                    mediaKind: item.mediaKind, fileSize: item.fileSize,
                    scannedIdentity: item.primaryFile.scannedIdentity, metadataIsLoaded: false))
            }
            let opening = OpeningSessionState(snapshot: .init(items: inventory), viewMode: .grid, sourceAccess: nil)
            let ready = inventory.prefix(4).map { item in
                PhotoItem(primaryFile: PhotoFile(id: item.id, url: item.primaryURL,
                    captureDate: Date(timeIntervalSince1970: 1_792_440_000),
                    cameraModel: "Synthetic camera", lensModel: "23 mm fixture lens",
                    fileSize: item.fileSize, scannedIdentity: item.primaryFile.scannedIdentity))
            }
            XCTAssertEqual(opening.applyMetadata(ready.map { OpeningMetadataUpdate(item: $0) }), 4)
            fixture.store.presentOpeningSessionForTesting(opening, folder: fixture.media,
                progress: .init(stage: .metadata, completed: 4, total: inventory.count))
            return Surface(view: AnyView(SessionView(store: fixture.store)), size: CGSize(width: 1280, height: 800), requiresToolbar: true)
        },
        Scenario(name: "session-opening-folder", description: "Read-only opening on the remembered folder in Grid: Ready's Folders pane reserved, header disabled.") { fixture in
            try await fixture.rememberedFolder(ready: false, mode: .grid)
        },
        Scenario(name: "session-opening-folder-narrow", description: "The same opening at the 900-point minimum window width.") { fixture in
            try await fixture.rememberedFolder(ready: false, mode: .grid, width: 900)
        },
        Scenario(name: "session-ready-folder", description: "The same remembered folder at Ready in Grid, for the opening pair.") { fixture in
            try await fixture.rememberedFolder(ready: true, mode: .grid)
        },
        Scenario(name: "session-opening-folder-gallery", description: "Read-only opening on the remembered folder in Gallery.") { fixture in
            try await fixture.rememberedFolder(ready: false, mode: .gallery)
        },
        Scenario(name: "session-ready-folder-gallery", description: "The same remembered folder at Ready in Gallery, for the opening pair.") { fixture in
            try await fixture.rememberedFolder(ready: true, mode: .gallery)
        },
        Scenario(name: "session-opening-folder-breadcrumb", description: "Read-only opening on the remembered folder with Folders hidden: disabled breadcrumb.") { fixture in
            try await fixture.rememberedFolder(ready: false, mode: .grid, showsFolders: false)
        },
        Scenario(name: "session-ready-folder-breadcrumb", description: "The same remembered folder at Ready with Folders hidden.") { fixture in
            try await fixture.rememberedFolder(ready: true, mode: .grid, showsFolders: false)
        },
        Scenario(name: "sheet-rename", description: "Rename setup with generated photos and video; native grouped form and fixed actions.") { fixture in
            fixture.ready(mode: .gallery)
            return Surface(view: AnyView(RenameFilesView(store: fixture.store)), size: CGSize(width: 680, height: 650))
        },
        Scenario(name: "sheet-organize", description: "Organize setup with generated photos and video; native grouped form and fixed actions.") { fixture in
            fixture.ready(mode: .gallery)
            return Surface(view: AnyView(OrganizeSourceView(store: fixture.store)), size: CGSize(width: 680, height: 650))
        },
        Scenario(name: "sheet-organize-metadata", description: "Organize setup with an added Camera level and its round Remove button.") { fixture in
            fixture.ready(mode: .gallery)
            var configuration = SourceOrganizationConfiguration.initial(hasMultipleTopLevelFolders: false)
            configuration.levels.append(SourceOrganizationLevel(kind: .camera, isEnabled: true))
            fixture.store.presentSourceOrganization(configuration: configuration)
            fixture.store.isOrganizePresented = false
            return Surface(view: AnyView(OrganizeSourceView(store: fixture.store)), size: CGSize(width: 680, height: 650))
        },
        Scenario(name: "session-recovery-warning", description: "Production interrupted-operation warning with distinct remedies over a disposable Gallery session.") { fixture in
            fixture.ready(mode: .gallery)
            var report = FileOperationJournal.RecoveryReport()
            report.unresolvedOperations = 1
            report.unresolvedFiles = 1
            report.details = ["A file changed since the operation began."]
            fixture.store.presentOperationRecoveryReportForTesting(report)
            return Surface(view: AnyView(RootView(store: fixture.store)), size: CGSize(width: 1280, height: 800), requiresToolbar: true)
        },
        Scenario(name: "session-camera", description: "Photos on a camera that also holds clips it can't send.") { fixture in
            fixture.camera()
            fixture.store.cameraNotice = L10n.plural("“%@” can’t send %lld files by cable, so they aren’t shown. Use a card reader for them: %@",
                                                     5, arguments: ["X-T50", "DSCF0001.MOV, DSCF0002.MOV, DSCF0003.MOV…"])
            return Surface(view: AnyView(RootView(store: fixture.store)), size: CGSize(width: 1280, height: 800), requiresToolbar: true)
        },
        Scenario(name: "session-camera-reading", description: "A camera listed again after Rescan Folder.") { fixture in
            fixture.camera()
            fixture.store.isRefreshingCamera = true
            return Surface(view: AnyView(RootView(store: fixture.store)), size: CGSize(width: 1280, height: 800), requiresToolbar: true)
        },
        Scenario(name: "session-capture-bursts", description: "The line over a review of capture bursts.") { fixture in
            fixture.ready(mode: .grid)
            fixture.store.enterGroupedReview(.captureBursts)
            try await Task.sleep(for: .milliseconds(500))
            return Surface(view: AnyView(RootView(store: fixture.store)), size: CGSize(width: 1280, height: 800), requiresToolbar: true)
        },
        Scenario(name: "session-left-out-folder", description: "A folder whose name macOS can't read, named over the rest of the opened card.") { fixture in
            try await fixture.leftOut(["Holiday"])
        },
        Scenario(name: "session-left-out-folders", description: "The same notice for three such folders, one inside another folder.") { fixture in
            try await fixture.leftOut(["DCIM/Holiday", "Wedding", "Zoo"])
        },
        Scenario(name: "session-left-out-file", description: "The same notice for one photo file whose name macOS can't read.") { fixture in
            try await fixture.leftOut(["DCIM/Beach.JPG"])
        },
        Scenario(name: "session-left-out-files", description: "The same notice for 12 photo and video files.") { fixture in
            try await fixture.leftOut((10..<21).map { "DCIM/Beach \($0).JPG" } + ["DCIM/Clip.MOV"])
        },
        Scenario(name: "session-left-out-mixed", description: "The same notice for two folders and three files: a folder is named first.") { fixture in
            try await fixture.leftOut(["Holiday", "Wedding", "DCIM/Beach 1.JPG", "DCIM/Beach 2.JPG", "DCIM/Clip.MOV"])
        },
        Scenario(name: "dialog-left-out-decisions", description: "Older decisions that may be inside a left-out folder: Close Folder is the only choice (live capture shows the alert).") { fixture in
            try fixture.writeOlderSession(recordedIn: fixture.media.path)
            return try await fixture.leftOut(["DCIM/Holiday", "Wedding"])
        },
        Scenario(name: "welcome-left-out-decisions", description: "The same explanation on Welcome for a session from another location, without Open as New Session.") { fixture in
            try fixture.writeOlderSession(recordedIn: "/Volumes/Old card", includesPresentFile: false)
            fixture.leaveOut(["Holiday"])
            defer { FolderScanner.extraEntriesForTesting.removeAll() }
            fixture.store.openFolder(fixture.media)
            try await fixture.wait { fixture.store.canOpenMismatchedSessionAnyway }
            fixture.store.openMismatchedSessionAnyway()
            try await fixture.wait { fixture.store.scanError != nil && !fixture.store.canOpenMismatchedSessionAnyway }
            return try fixture.welcome(recent: true, drives: false)
        },
        Scenario(name: "sheet-export", description: "Export setup beside its inline checks and result states.") { fixture in
            fixture.ready(mode: .gallery)
            return fixture.sheet(ExportView(store: fixture.store))
        },
        Scenario(name: "sheet-export-pairs", description: "Export with a RAW+JPEG pair: Share is a menu that asks which files to send.") { fixture in
            let first = fixture.items[0]
            let raw = first.primaryURL.deletingPathExtension().appendingPathExtension("CR3")
            try Data("Disposable RAW stand-in".utf8).write(to: raw)
            fixture.items[0] = PhotoItem(id: raw.lastPathComponent, primaryURL: raw, pairedURL: first.primaryURL,
                captureDate: first.captureDate, cameraModel: first.cameraModel, lensModel: first.lensModel,
                fileSize: first.fileSize, rating: .yes)
            fixture.ready(mode: .gallery)
            return fixture.sheet(ExportView(store: fixture.store))
        },
        Scenario(name: "sheet-export-camera", description: "Export with photos on a camera, which can only be copied.") { fixture in
            fixture.camera()
            return fixture.sheet(ExportView(store: fixture.store))
        },
        Scenario(name: "sheet-export-xmp-failure", description: "Export with a failed source-sidecar inspection.") { fixture in
            fixture.ready(mode: .gallery)
            return fixture.sheet(ExportView(store: fixture.store, exporter: ExportManager(), xmpInspector: { _, _ in
                throw CocoaError(.fileReadNoPermission)
            }))
        },
        Scenario(name: "panel-export-progress", description: "Copy in the progress panel after the Export sheet handed it off: centered headline, bar with its stop ✕, count and notes.") { fixture in
            fixture.ready(mode: .gallery)
            fixture.store.announce = { _ in }
            fixture.store.progressPanelMountDelay = .zero
            let exporter = ExportManager()
            fixture.store.presentExportForTesting(exporter: exporter)
            _ = fixture.store.exportWillStart(mode: .copy)
            exporter.state = .working(mode: .copy, completedBytes: 42_000_000, totalBytes: 100_000_000)
            return Surface(view: AnyView(RootView(store: fixture.store)), size: CGSize(width: 1280, height: 800), requiresToolbar: true)
        },
        Scenario(name: "sheet-export-result", description: "Export result with problems: it stays in the sheet, which hugs its content.") { fixture in
            fixture.ready(mode: .gallery)
            let exporter = ExportManager()
            exporter.state = .finished(.init(mode: .copy, files: 9, failedPhotos: 1,
                inconsistentPhotos: 0, cancelled: false, cancellationReason: nil,
                journalFailure: false, recoveryRequired: false, failureMessage: nil,
                destination: fixture.media, destinations: [fixture.media], xmpSummary: nil))
            return fixture.sheet(ExportView(store: fixture.store, exporter: exporter))
        },
        Scenario(name: "panel-export-complete", description: "Clean Copy result in the floating status panel over the Gallery, after the Export sheet closes.") { fixture in
            fixture.ready(mode: .gallery)
            fixture.store.announce = { _ in }
            fixture.store.resultPanelVisibleDuration = .seconds(600)
            fixture.store.isExportPresented = true
            fixture.store.simulateCopyLifecycleForTesting()
            fixture.store.presentExportCompletion(.init(mode: .copy, files: 2, failedPhotos: 0,
                inconsistentPhotos: 0, cancelled: false, cancellationReason: nil,
                journalFailure: false, recoveryRequired: false, failureMessage: nil,
                destination: fixture.media, destinations: [fixture.media], xmpSummary: nil))
            return Surface(view: AnyView(RootView(store: fixture.store)), size: CGSize(width: 1280, height: 800), requiresToolbar: true)
        },
        Scenario(name: "sheet-support-letter-116", description: "Alex's letter for people who updated to 1.16: what is new, then how to help (direct download).") { fixture in
            fixture.sheet(SupportLetterView(letter: .release116))
        },
        Scenario(name: "sheet-support-letter", description: "Alex's short letter for everyone else, after several finished jobs (direct download).") { fixture in
            fixture.sheet(SupportLetterView(letter: .support))
        },
        Scenario(name: "sheet-support-letter-again", description: "Alex's later letters, with Don’t Ask Again (direct download).") { fixture in
            fixture.sheet(SupportLetterView(letter: .again))
        },
        Scenario(name: "sheet-support-letter-again-store", description: "Alex's later letters in the App Store build.") { fixture in
            fixture.sheet(SupportLetterView(letter: .again, route: .tip))
        },
        Scenario(name: "sheet-support-letter-116-store", description: "The 1.16 letter in the App Store build, with Leave a Tip….") { fixture in
            fixture.sheet(SupportLetterView(letter: .release116, route: .tip))
        },
        Scenario(name: "sheet-support-letter-store", description: "The short letter in the App Store build, with Leave a Tip….") { fixture in
            fixture.sheet(SupportLetterView(letter: .support, route: .tip))
        },
        Scenario(name: "panel-xmp-complete", description: "Clean Metadata (XMP) result in the status panel: its title and one count line, zero counts left out.") { fixture in
            fixture.ready(mode: .gallery)
            fixture.store.announce = { _ in }
            fixture.store.resultPanelVisibleDuration = .seconds(600)
            if let notice = CountReportNotice(xmp: XMPPublicationResult(created: 3, updated: 2, alreadyCurrent: 1,
                    skipped: 0, conflicts: 0, failed: 0, cancelled: false, details: [])) {
                fixture.store.presentCountReportForTesting(notice)
            }
            return Surface(view: AnyView(RootView(store: fixture.store)), size: CGSize(width: 1280, height: 800), requiresToolbar: true)
        },
        Scenario(name: "panel-photos-organize-complete", description: "Clean Add to Album result in the status panel: its title and the count added to the album.") { fixture in
            fixture.ready(mode: .gallery)
            fixture.store.announce = { _ in }
            fixture.store.resultPanelVisibleDuration = .seconds(600)
            if let notice = CountReportNotice(album: PhotosOrganizationReport(disposition: .completed, requested: 12,
                    verified: 12, alreadyPresent: 0, missing: 0, uncertain: 0, unprocessed: 0,
                    destinationPath: "Photos Library › Keepers")) {
                fixture.store.presentCountReportForTesting(notice)
            }
            return Surface(view: AnyView(RootView(store: fixture.store)), size: CGSize(width: 1280, height: 800), requiresToolbar: true)
        },
        Scenario(name: "panel-rename-complete", description: "Clean Rename result in the status panel: count, ⌘Z reminder, Undo and Close; it stays until closed.") { fixture in
            fixture.ready(mode: .gallery)
            fixture.store.announce = { _ in }
            fixture.store.rate(.yes, at: 0) // ⌘Z can run, as after a real Rename's refresh.
            fixture.store.treatsNoticeAsNextUndoForTesting = true
            fixture.store.resultPanelVisibleDuration = .seconds(600)
            fixture.store.presentSourceFileOperationNoticeForTesting(kind: .rename,
                outcome: .init(movedFiles: 10, failedItems: 0, message: nil, wasUndo: false), undoRecordID: UUID())
            return Surface(view: AnyView(RootView(store: fixture.store)), size: CGSize(width: 1280, height: 800), requiresToolbar: true)
        },
        Scenario(name: "panel-organize-refreshing", description: "Clean Organize result in the status panel while the session refreshes.") { fixture in
            fixture.ready(mode: .gallery)
            fixture.store.announce = { _ in }
            fixture.store.resultPanelVisibleDuration = .seconds(600)
            fixture.store.presentSourceFileOperationNoticeForTesting(kind: .organization,
                outcome: .init(movedFiles: 10, failedItems: 0, message: nil, wasUndo: false))
            fixture.store.phase = .scanning(found: 9)
            return Surface(view: AnyView(RootView(store: fixture.store)), size: CGSize(width: 1280, height: 800), requiresToolbar: true)
        },
        Scenario(name: "panel-restore-complete", description: "Clean restore after Undo in the status panel: Close only.") { fixture in
            fixture.ready(mode: .gallery)
            fixture.store.announce = { _ in }
            fixture.store.resultPanelVisibleDuration = .seconds(600)
            fixture.store.presentSourceFileOperationNoticeForTesting(kind: .rename,
                outcome: .init(movedFiles: 10, failedItems: 0, message: nil, wasUndo: true))
            return Surface(view: AnyView(RootView(store: fixture.store)), size: CGSize(width: 1280, height: 800), requiresToolbar: true)
        },
        Scenario(name: "panel-clean-up-progress", description: "Clean Up's progress panel over the same Gallery, for comparison with the Export panel.") { fixture in
            fixture.ready(mode: .gallery)
            fixture.store.announce = { _ in }
            fixture.store.progressPanelMountDelay = .zero
            fixture.store.presentCleanUpProgressForTesting(CleanUpProgress(action: .movingToTrash, done: 3, total: 8))
            return Surface(view: AnyView(RootView(store: fixture.store)), size: CGSize(width: 1280, height: 800), requiresToolbar: true)
        },
        Scenario(name: "sheet-export-xmp-preparing", description: "Export checking XMP sidecars before Copy with XMP: an inline row in the setup, with Stop Checking.") { fixture in
            fixture.ready(mode: .gallery)
            let exporter = ExportManager()
            fixture.store.presentExportForTesting(exporter: exporter)
            exporter.state = .preparingXMP(.copy)
            return fixture.sheet(ExportView(store: fixture.store))
        },
        Scenario(name: "sheet-export-routing-preparing", description: "Export checking a routed Copy plan: an inline row in the setup, with Cancel.") { fixture in
            fixture.ready(mode: .gallery)
            let exporter = ExportManager()
            exporter.state = .preparingMultiDestination
            return fixture.sheet(ExportView(store: fixture.store, exporter: exporter, routesCopies: true))
        },
        Scenario(name: "sheet-xmp-result", description: "Metadata (XMP) complete: counts in a sheet that fits them.") { fixture in
            fixture.ready(mode: .gallery)
            fixture.store.presentXMPPublicationForTesting(.finished(XMPPublicationResult(created: 3, updated: 2,
                alreadyCurrent: 1, skipped: 0, conflicts: 0, failed: 0, cancelled: false, details: [])))
            return fixture.sheet(ExportView(store: fixture.store, exporter: ExportManager(), mode: .metadataXMP))
        },
        Scenario(name: "sheet-xmp-failed", description: "Metadata (XMP) failure in a fitted sheet; OK returns to setup.") { fixture in
            fixture.ready(mode: .gallery)
            fixture.store.presentXMPPublicationForTesting(.failed("The sidecar folder is read-only."))
            return fixture.sheet(ExportView(store: fixture.store, exporter: ExportManager(), mode: .metadataXMP))
        },
        Scenario(name: "sheet-photos-chooser", description: "Apple Photos chooser with a made-up library and one album.") { fixture in
            await fixture.photosChooser()
        },
        Scenario(name: "sheet-photos-chooser-dates", description: "Apple Photos chooser with a start and an end date.") { fixture in
            await fixture.photosChooser(dated: true)
        },
        Scenario(name: "sheet-photos-chooser-downloads-off", description: "Apple Photos chooser after Download from iCloud was turned off.") { fixture in
            fixture.store.setPhotosDownloads(allowed: false)
            return await fixture.photosChooser()
        },
        Scenario(name: "sheet-photos-chooser-denied", description: "Apple Photos chooser without permission to read the library.") { fixture in
            await fixture.photosChooser(denied: true)
        },
        Scenario(name: "sheet-photos-organize", description: "Add to Album choosing an album inside a folder.") { fixture in
            fixture.ready(mode: .gallery)
            let model = PhotosOrganizationReviewModel(hierarchy: [
                .init(id: "folder", title: "Archive", parentIdentifier: nil,
                      kind: .folder, canAddAssets: false, canCreateAlbum: true),
                .init(id: "album", title: "Disposable review album", parentIdentifier: "folder",
                      kind: .album, canAddAssets: true, canCreateAlbum: false)],
                scopeCounts: [.all: 8_013, .filtered: 100, .selected: 1], phase: .choosing)
            model.choices = try PhotosOrganizationChoices.prepare(model.hierarchy)
            return fixture.sheet(PhotosOrganizationView(model: model, onConfirm: { _ in },
                onDismiss: {}, onReload: {}))
        },
        Scenario(name: "sheet-photos-organize-result", description: "Add to Album result in a sheet that fits it.") { fixture in
            fixture.ready(mode: .gallery)
            let model = PhotosOrganizationReviewModel(phase: .finished(.init(disposition: .completed, requested: 10,
                verified: 10, alreadyPresent: 0, missing: 0, uncertain: 0, unprocessed: 0, message: nil, destinationPath: "Trips")))
            return fixture.sheet(PhotosOrganizationView(model: model, onConfirm: { _ in },
                onDismiss: {}, onReload: {}))
        },
        Scenario(name: "panel-xmp-publishing", description: "Metadata (XMP) writing sidecars in the progress panel, with its stop ✕.") { fixture in
            fixture.ready(mode: .gallery)
            fixture.store.announce = { _ in }
            fixture.store.progressPanelMountDelay = .zero
            fixture.store.presentXMPPublicationForTesting(.publishing(done: 4, total: 10))
            fixture.store.beginExportJob(.xmp, owner: nil)
            return Surface(view: AnyView(RootView(store: fixture.store)), size: CGSize(width: 1280, height: 800), requiresToolbar: true)
        },
        Scenario(name: "panel-export-copy-stopping", description: "Copy in the progress panel after Stop: a disabled ✕ and the Stopping… headline.") { fixture in
            fixture.ready(mode: .gallery)
            fixture.store.announce = { _ in }
            fixture.store.progressPanelMountDelay = .zero
            let exporter = ExportManager()
            fixture.store.presentExportForTesting(exporter: exporter)
            _ = fixture.store.exportWillStart(mode: .copy)
            exporter.state = .working(mode: .copy, completedBytes: 42_000_000, totalBytes: 100_000_000)
            exporter.setCancellingCopyForTesting()
            return Surface(view: AnyView(RootView(store: fixture.store)), size: CGSize(width: 1280, height: 800), requiresToolbar: true)
        },
        Scenario(name: "sheet-export-result-long", description: "Export result with problems naming a destination folder with many line breaks.") { fixture in
            fixture.ready(mode: .gallery)
            let exporter = ExportManager()
            let folder = fixture.media.deletingLastPathComponent().appendingPathComponent(
                (1...40).map { "L\($0)" }.joined(separator: "\n"), isDirectory: true)
            exporter.state = .finished(.init(mode: .copy, files: 9, failedPhotos: 1,
                inconsistentPhotos: 0, cancelled: false, cancellationReason: nil,
                journalFailure: false, recoveryRequired: false, failureMessage: nil,
                destination: folder, destinations: [folder], xmpSummary: nil))
            return fixture.sheet(ExportView(store: fixture.store, exporter: exporter))
        },
        Scenario(name: "panel-rename-progress", description: "Rename's progress panel over the Gallery, after its sheet handed the job off.") { fixture in
            fixture.ready(mode: .gallery)
            fixture.store.announce = { _ in }
            fixture.store.progressPanelMountDelay = .zero
            fixture.store.beginProgressFlow(.rename, origin: .sheet)
            fixture.store.presentSourceFileOperationForTesting(progress: .init(action: .organizing, done: 4, total: 10))
            return Surface(view: AnyView(RootView(store: fixture.store)), size: CGSize(width: 1280, height: 800), requiresToolbar: true)
        },
        Scenario(name: "sheet-rename-result", description: "Rename result with problems in its own sheet after the panel (clean results go to the status panel).") { fixture in
            fixture.ready(mode: .gallery)
            fixture.store.rate(.no, at: 0)
            fixture.store.treatsNoticeAsNextUndoForTesting = true
            let outcome = SourceOrganizationOutcome(movedFiles: 8, failedItems: 2, message: nil,
                wasUndo: false, undoRecordID: UUID())
            fixture.store.presentSourceOperationProblemForTesting(kind: .rename, outcome: outcome)
            return fixture.sheet(SourceOperationProblemSheet(store: fixture.store, problem: .init(kind: .rename, outcome: outcome)))
        },
        Scenario(name: "sheet-rename-partial", description: "Partial rename result with completed work and available Undo.") { fixture in
            fixture.ready(mode: .gallery)
            fixture.store.rate(.no, at: 0)
            fixture.store.treatsNoticeAsNextUndoForTesting = true
            let outcome = SourceOrganizationOutcome(movedFiles: 1, failedItems: 1,
                message: "One file could not be changed and kept its original path.", wasUndo: false,
                undoRecordID: UUID())
            fixture.store.presentSourceOperationProblemForTesting(kind: .rename, outcome: outcome)
            return fixture.sheet(SourceOperationProblemSheet(store: fixture.store, problem: .init(kind: .rename, outcome: outcome)).environment(\.layoutDirection, .leftToRight))
        },
        Scenario(name: "sheet-rename-partial-rtl", description: "Partial rename result with completed work and available Undo.") { fixture in
            fixture.ready(mode: .gallery)
            fixture.store.rate(.no, at: 0)
            fixture.store.treatsNoticeAsNextUndoForTesting = true
            let outcome = SourceOrganizationOutcome(movedFiles: 1, failedItems: 1,
                message: "One file could not be changed and kept its original path.", wasUndo: false,
                undoRecordID: UUID())
            fixture.store.presentSourceOperationProblemForTesting(kind: .rename, outcome: outcome)
            return fixture.sheet(SourceOperationProblemSheet(store: fixture.store, problem: .init(kind: .rename, outcome: outcome)).environment(\.layoutDirection, .rightToLeft))
        },
        Scenario(name: "sheet-organize-partial", description: "Partial organize result with completed work and available Undo.") { fixture in
            fixture.ready(mode: .gallery)
            fixture.store.rate(.no, at: 0)
            fixture.store.treatsNoticeAsNextUndoForTesting = true
            let outcome = SourceOrganizationOutcome(movedFiles: 1, failedItems: 1,
                message: "One file could not be changed and kept its original path.", wasUndo: false,
                undoRecordID: UUID())
            fixture.store.presentSourceOperationProblemForTesting(kind: .organization, outcome: outcome)
            return fixture.sheet(SourceOperationProblemSheet(store: fixture.store, problem: .init(kind: .organization, outcome: outcome)).environment(\.layoutDirection, .leftToRight))
        },
        Scenario(name: "sheet-organize-partial-rtl", description: "Partial organize result with completed work and available Undo.") { fixture in
            fixture.ready(mode: .gallery)
            fixture.store.rate(.no, at: 0)
            fixture.store.treatsNoticeAsNextUndoForTesting = true
            let outcome = SourceOrganizationOutcome(movedFiles: 1, failedItems: 1,
                message: "One file could not be changed and kept its original path.", wasUndo: false,
                undoRecordID: UUID())
            fixture.store.presentSourceOperationProblemForTesting(kind: .organization, outcome: outcome)
            return fixture.sheet(SourceOperationProblemSheet(store: fixture.store, problem: .init(kind: .organization, outcome: outcome)).environment(\.layoutDirection, .rightToLeft))
        },
        Scenario(name: "panel-organize-progress", description: "Organize's progress panel over the Gallery, after its sheet handed the job off.") { fixture in
            fixture.ready(mode: .gallery)
            fixture.store.announce = { _ in }
            fixture.store.progressPanelMountDelay = .zero
            fixture.store.beginProgressFlow(.organize, origin: .sheet)
            fixture.store.presentSourceFileOperationForTesting(progress: .init(action: .organizing, done: 4, total: 10))
            return Surface(view: AnyView(RootView(store: fixture.store)), size: CGSize(width: 1280, height: 800), requiresToolbar: true)
        },
        Scenario(name: "sheet-organize-save-failed", description: "Organize setup after the save before the move failed: the error and Retry Saving.") { fixture in
            fixture.ready(mode: .gallery)
            fixture.store.organizationError = L10n.text("Louppe could not save the current ratings safely. Retry Saving before organizing the source folder.")
            return fixture.sheet(OrganizeSourceView(store: fixture.store))
        },
        Scenario(name: "sheet-organize-review-save-failed", description: "Organize's move review after the save before the move failed: the error at the top, with Retry Saving.") { fixture in
            fixture.ready(mode: .gallery)
            fixture.store.organizationError = L10n.text("Louppe could not save the current ratings safely. Retry Saving before organizing the source folder.")
            let snapshot = fixture.store.sourceOrganizationPlanningSnapshot(scope: .all)!
            let plan = try! SourceOrganizationPlanner.makePlan(sourceFolder: snapshot.sourceFolder,
                selectedItems: snapshot.selectedItems, familyContextItems: snapshot.familyContextItems,
                configuration: SourceOrganizationConfiguration.initial(hasMultipleTopLevelFolders: false),
                knownOriginFolderPathBytesByFileID: snapshot.knownOriginFolderPathBytesByFileID)
            return fixture.sheet(OrganizeSourceView(store: fixture.store).confirmationView(plan)
                .operationSheetFrame(width: 680, height: 330))
        },
        Scenario(name: "sheet-organize-result", description: "Organize result with problems in its own sheet after the panel (clean results go to the status panel).") { fixture in
            fixture.ready(mode: .gallery)
            fixture.store.rate(.no, at: 0)
            fixture.store.treatsNoticeAsNextUndoForTesting = true
            let outcome = SourceOrganizationOutcome(movedFiles: 8, failedItems: 2, message: nil,
                wasUndo: false, undoRecordID: UUID())
            fixture.store.presentSourceOperationProblemForTesting(kind: .organization, outcome: outcome)
            return fixture.sheet(SourceOperationProblemSheet(store: fixture.store, problem: .init(kind: .organization, outcome: outcome)))
        },
        Scenario(name: "panel-photos-open-preparing", description: "Apple Photos opening a selection in the progress panel: preparing items, with Cancel as the ✕.") { fixture in
            fixture.ready(mode: .gallery)
            fixture.store.announce = { _ in }
            fixture.store.progressPanelMountDelay = .zero
            fixture.store.beginProgressFlow(.photosOpen, origin: .sheet)
            fixture.store.photosBrowser.isOpening = true
            fixture.store.photosBrowser.progress = PhotosBatchProgress(completed: 12, total: 100, downloadFraction: 0.4)
            return Surface(view: AnyView(RootView(store: fixture.store)), size: CGSize(width: 1280, height: 800), requiresToolbar: true)
        },
        Scenario(name: "panel-photos-open-saving", description: "Apple Photos opening a selection in the progress panel: saving decisions first (moving bar).") { fixture in
            fixture.ready(mode: .gallery)
            fixture.store.announce = { _ in }
            fixture.store.progressPanelMountDelay = .zero
            fixture.store.beginProgressFlow(.photosOpen, origin: .sheet)
            fixture.store.photosBrowser.isOpening = true
            return Surface(view: AnyView(RootView(store: fixture.store)), size: CGSize(width: 1280, height: 800), requiresToolbar: true)
        },
        Scenario(name: "sheet-photos-organize-loading", description: "Add to Album reading albums and folders: an inline row in the setup, with Cancel.") { fixture in
            fixture.ready(mode: .gallery)
            return fixture.sheet(PhotosOrganizationView(model: PhotosOrganizationReviewModel(phase: .loading),
                onConfirm: { _ in }, onDismiss: {}, onReload: {}))
        },
        Scenario(name: "sheet-xmp-checking", description: "Metadata (XMP) checking before its total is known: an inline row in the setup, with Stop Checking and no count.") { fixture in
            fixture.ready(mode: .gallery)
            fixture.store.presentXMPPublicationForTesting(.preflighting(done: 0, total: 0))
            return fixture.sheet(ExportView(store: fixture.store, exporter: ExportManager(), mode: .metadataXMP))
        },
        Scenario(name: "panel-photos-organize-progress", description: "Add to Album in the progress panel, after its review sheet handed the job off.") { fixture in
            fixture.ready(mode: .gallery)
            fixture.store.announce = { _ in }
            fixture.store.progressPanelMountDelay = .zero
            fixture.store.beginProgressFlow(.addToAlbum, origin: .sheet)
            fixture.store.photosOrganizationModel.phase = .working(message: "Adding to Album…", completed: 4, total: 10)
            return Surface(view: AnyView(RootView(store: fixture.store)), size: CGSize(width: 1280, height: 800), requiresToolbar: true)
        },
        // Picks, not progress (1.15): Yes/No totals, Unmarked, no completion marks.
        Scenario(name: "session-gallery-totals-yes-only", description: "Gallery toolbar totals with Yes only: No stays hidden at zero.") { fixture in
            fixture.ready(mode: .gallery)
            fixture.clearNoDecisions()
            return Surface(view: AnyView(SessionView(store: fixture.store)), size: CGSize(width: 1280, height: 800), requiresToolbar: true)
        },
        Scenario(name: "session-grid-totals-yes-only", description: "Grid toolbar totals with Yes only: No stays hidden at zero.") { fixture in
            fixture.ready(mode: .grid)
            fixture.clearNoDecisions()
            return Surface(view: AnyView(SessionView(store: fixture.store)), size: CGSize(width: 1280, height: 800), requiresToolbar: true)
        },
        Scenario(name: "dialog-open-with-many", description: "Open With confirmation for 312 originals in Photoshop (live capture shows the alert; nothing opens).") { fixture in
            try openWithConfirmation(fixture, defaultApp: false)
        },
        Scenario(name: "dialog-open-with-many-default", description: "Open With confirmation for 312 originals in their default apps (live capture shows the alert).") { fixture in
            try openWithConfirmation(fixture, defaultApp: true)
        },
        Scenario(name: "session-folders-decided", description: "Folder tree with an all-decided folder: ordinary counts, no completion mark.") { fixture in
            try await fixture.decidedFolders()
        },
        Scenario(name: "dialog-clean-up", description: "Trash No + Unmarked confirmation with its No and Unmarked counts (live capture shows the dialog).") { fixture in
            fixture.ready(mode: .grid)
            fixture.store.cleanUpScope = .all
            fixture.store.requestCleanUp(.keepOnlyYes)
            return Surface(view: AnyView(SessionView(store: fixture.store)), size: CGSize(width: 1280, height: 800), requiresToolbar: true)
        },
        Scenario(name: "dialog-photos-delete", description: "Clean Up in an Apple Photos review with 4 selected: its menu and its confirmation, laid out as a page.") { fixture in
            try await fixture.photosDeletion(.selection)
        },
        Scenario(name: "dialog-photos-delete-left-out", description: "The same for Trash No, with shared items and a burst shot left out.") { fixture in
            try await fixture.photosDeletion(.trashNo, locked: ["asset-4", "asset-5"], bursts: ["asset-6": ["unseen"]])
        },
        Scenario(name: "session-photos-info", description: "Info for one photo of an Apple Photos review.") { fixture in
            let store = try await fixture.photosReview()
            return Surface(view: AnyView(SessionView(store: store)), size: CGSize(width: 1280, height: 800), requiresToolbar: true)
        },
        Scenario(name: "session-photos-info-selection", description: "Info for several selected items of an Apple Photos review.") { fixture in
            let store = try await fixture.photosReview()
            store.setSelection([0, 1, 2, 3])
            return Surface(view: AnyView(SessionView(store: store)), size: CGSize(width: 1280, height: 800), requiresToolbar: true)
        },
        Scenario(name: "popover-filter-photos", description: "Filter in an Apple Photos review.") { fixture in
            let store = try await fixture.photosReview()
            return Surface(view: AnyView(FilterView(store: store)), size: CGSize(width: 340, height: 560))
        },
        Scenario(name: "popover-sort-photos", description: "Sort in an Apple Photos review.") { fixture in
            let store = try await fixture.photosReview()
            return Surface(view: AnyView(SortView(store: store)), size: CGSize(width: 340, height: 480))
        },
        Scenario(name: "sheet-export-photos", description: "Export in an Apple Photos review, which can only copy.") { fixture in
            let store = try await fixture.photosReview()
            return fixture.sheet(ExportView(store: store))
        },
        Scenario(name: "sheet-export-photos-downloads-off", description: "Export in an Apple Photos review while Download from iCloud is off.") { fixture in
            let store = try await fixture.photosReview(downloads: false)
            return fixture.sheet(ExportView(store: store))
        },
        Scenario(name: "panel-photos-copy-progress", description: "Copy from Apple Photos in the progress panel.") { fixture in
            let store = try await fixture.photosReview()
            store.announce = { _ in }
            store.progressPanelMountDelay = .zero
            let exporter = ExportManager()
            store.presentExportForTesting(exporter: exporter)
            _ = store.exportWillStart(mode: .copy)
            exporter.state = .working(mode: .copy, completedBytes: 9, totalBytes: 24)
            return Surface(view: AnyView(RootView(store: store)), size: CGSize(width: 1280, height: 800), requiresToolbar: true)
        },
        Scenario(name: "dialog-clear-stars-labels", description: "Clear Stars and Labels confirmation for more than 15 items (live capture shows the alert).") { fixture in
            _ = try fixture.sortedCollection(mode: .grid, direction: .leftToRight)
            fixture.store.selectAllVisible()
            fixture.store.setStarRating(.three)
            fixture.store.setIndex(0)
            fixture.store.requestClearStarsAndLabels()
            return Surface(view: AnyView(SessionView(store: fixture.store)), size: CGSize(width: 1280, height: 800), requiresToolbar: true)
        },
        // Scroller date label (1.15): presented through a test seam at a fixed knob position.
        Scenario(name: "session-grid-scroller-date", description: "Grid by date with the month label beside the dragged scroller knob.") { fixture in
            try datedGrid(fixture)
        },
        Scenario(name: "session-grid-scroller-date-plain", description: "The same Grid position without a knob drag: no label.") { fixture in
            try datedGrid(fixture)
        },
        Scenario(name: "session-grid-scroller-date-undated", description: "Grid by date scrolled to its undated tail: the knob label reads Unknown date, like the group header.") { fixture in
            try datedGrid(fixture, undatedTail: 40)
        },
        Scenario(name: "help-shortcuts", description: "Louppe Help from the top: the quick start and the first sections.") { _ in
            Surface(view: AnyView(LouppeHelpView().frame(width: 720, height: 900)), size: CGSize(width: 720, height: 900))
        },
        Scenario(name: "help-search", description: "Louppe Help scrolled to the shortcut table with a search typed.") { _ in
            Surface(view: AnyView(LouppeHelpView().frame(width: 720, height: 900)), size: CGSize(width: 720, height: 900))
        },
        Scenario(name: "settings-shortcuts-f", description: "Keyboard shortcuts with F chosen: the Mark Yes row.") { _ in
            Surface(view: AnyView(LouppeSettingsForm { ReviewShortcutsSettingsView(selectedKey: 3) }),
                    size: CGSize(width: 620, height: 600))
        },
        Scenario(name: "settings-shortcuts-d", description: "Keyboard shortcuts with D chosen: the Mark No row.") { _ in
            Surface(view: AnyView(LouppeSettingsForm { ReviewShortcutsSettingsView(selectedKey: 2) }),
                    size: CGSize(width: 620, height: 600))
        },
        Scenario(name: "settings-shortcuts-r", description: "Keyboard shortcuts with R chosen: Clear all Yes / No decisions.") { _ in
            Surface(view: AnyView(LouppeSettingsForm { ReviewShortcutsSettingsView(selectedKey: 15) }),
                    size: CGSize(width: 620, height: 600))
        }
    ]

    override func setUpWithError() throws {
        try super.setUpWithError()
        if ProcessInfo.processInfo.environment["LOUPPE_CAPTURE_LIST"] == "1" { return }
        guard let output = ProcessInfo.processInfo.environment["LOUPPE_CAPTURE_OUTPUT"], !output.isEmpty else {
            throw XCTSkip("Set LOUPPE_CAPTURE_OUTPUT or use Scripts/capture_ui.sh for opt-in screenshots.")
        }
    }

    func testCaptureNamedScenarios() async throws {
        let env = ProcessInfo.processInfo.environment
        // `capture_ui.sh --language`: the app language for this process only
        // (a volatile domain, set before `L10n.language` is first read).
        let language = env["LOUPPE_CAPTURE_LANGUAGE"].flatMap { $0.isEmpty ? nil : $0 }
        if let language {
            UserDefaults.standard.setVolatileDomain(["AppleLanguages": [language]], forName: UserDefaults.argumentDomain)
            XCTAssertEqual(L10n.language, language, "Unsupported capture language")
        }
        // `capture_ui.sh --accent`: a custom accent for this run, never saved.
        let accent = env["LOUPPE_CAPTURE_ACCENT"].flatMap { $0.isEmpty ? nil : $0 }
        let previousAccent = LouppeAccentStore.shared.palette
        defer { LouppeAccentStore.shared.show(previousAccent) }
        if let accent {
            let hex = try XCTUnwrap(accent.count == 6 ? UInt32(accent, radix: 16) : nil, "Expected an accent such as 1F8A8A")
            LouppeAccentStore.shared.show(AccentPalette(choice: AccentRGB(hex)))
        }
        let suffix = (language.map { "-\($0)" } ?? "") + (accent.map { "-accent-\($0)" } ?? "")
        if env["LOUPPE_CAPTURE_LIST"] == "1" {
            for scenario in Self.registry { print("\(scenario.name)\t\(scenario.description)") }
            return
        }
        let live = env["LOUPPE_CAPTURE_LIVE"] == "1"
        if live {
            try requireForegroundUI()
            guard #available(macOS 14.4, *) else {
                throw CaptureError.invalidSelection("Live capture requires macOS 14.4 or newer")
            }
        }
        let output = URL(fileURLWithPath: try XCTUnwrap(env["LOUPPE_CAPTURE_OUTPUT"]), isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let appearanceName = env["LOUPPE_CAPTURE_APPEARANCE"] ?? "both"
        let appearances: [OffscreenCapture.Appearance]
        if appearanceName == "both" { appearances = [.light, .dark] }
        else { appearances = [try XCTUnwrap(OffscreenCapture.Appearance(rawValue: appearanceName), "Expected light, dark or both")] }
        let pair = env["LOUPPE_CAPTURE_PAIR"].flatMap { value in
            value.isEmpty ? nil : value.components(separatedBy: ",")
        }
        if let pair {
            guard pair.count == 2, pair.allSatisfy({ name in Self.registry.contains { $0.name == name } }) else {
                throw CaptureError.invalidSelection("Pair mode requires two exact scenario names")
            }
        }
        let patterns = (env["LOUPPE_CAPTURE_SCENARIOS"] ?? "*").components(separatedBy: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        for pattern in patterns where pair == nil {
            guard Self.registry.contains(where: { Self.matches($0.name, pattern: pattern) }) else {
                throw CaptureError.invalidSelection("No scenario matches '\(pattern)'; use --list")
            }
        }
        let selected = Self.registry.filter { scenario in
            pair?.contains(scenario.name) ?? patterns.contains { Self.matches(scenario.name, pattern: $0) }
        }
        guard !selected.isEmpty else { throw CaptureError.invalidSelection("No scenarios selected") }
        let metadata = try repositoryMetadata()
        var entries: [(file: String, name: String, description: String, appearance: String)] = []
        let frontmostBefore = NSWorkspace.shared.frontmostApplication?.processIdentifier
        for appearance in appearances {
            for scenario in selected {
                let fixture = try Fixture()
                defer { fixture.cleanUp() }
                let surface: Surface
                if live && scenario.name.hasPrefix("popover-") {
                    fixture.ready(mode: .grid)
                    let direction: LayoutDirection = scenario.name.hasSuffix("-rtl") ? .rightToLeft : .leftToRight
                    surface = Surface(view: AnyView(SessionView(store: fixture.store).environment(\.layoutDirection, direction)),
                                      size: CGSize(width: 1280, height: 800), requiresToolbar: true)
                } else if live && ["sheet-rename", "sheet-organize"].contains(scenario.name) {
                    // RootView presents Rename and Organize, as in the app.
                    fixture.ready(mode: .gallery)
                    surface = Surface(view: AnyView(RootView(store: fixture.store)),
                                      size: CGSize(width: 1280, height: 800), requiresToolbar: true)
                } else {
                    surface = try await scenario.builder(fixture)
                }
                let controller = OffscreenCapture.host(surface.view, defaults: fixture.defaults,
                    appearance: appearance, bridgesScene: surface.settingsTab == nil)
                let file = "\(scenario.name)\(suffix)-\(appearance.rawValue)\(live ? "-live-active" : "").png"
                let prepare: (NSViewController) throws -> Void = { controller in
                    try self.selectSettingsTab(surface.settingsTab, in: controller)
                    if scenario.name == "session-photos-portrait" {
                        for surface in OffscreenCapture.descendants(of: controller.view).compactMap({ $0 as? GalleryVideoSurfaceView }) {
                            print("CAPTURE PHOTOS portrait metadata=\(String(describing: fixture.items.first?.videoDimensions)) presentation=\(surface.presentationSize) bounds=\(surface.bounds) layer=\(surface.playerLayer.frame)")
                        }
                    }
                    if scenario.name == "settings-general-appearance" {
                        let root = controller.view.window?.contentView?.superview ?? controller.view
                        let well = try XCTUnwrap(OffscreenCapture.descendants(of: root).compactMap { $0 as? NSColorWell }.first)
                        // Its section header above and the next section below.
                        well.scrollToVisible(well.bounds.insetBy(dx: 0, dy: -150))
                    }
                    if scenario.name.hasPrefix("session-gallery-video"), let video = fixture.store.currentItem {
                        // A fixed paused timestamp keeps the still deterministic.
                        fixture.store.videoPlayback.pause()
                        XCTAssertTrue(fixture.store.videoPlayback.seek(video, to: 0.5))
                    }
                    if scenario.name.hasPrefix("session-sorted-") { fixture.store.sort.ascending = false }
                    if scenario.name.hasPrefix("session-grid-scroller-date") {
                        try Self.scrollGrid(in: controller, showsKnobLabel: scenario.name != "session-grid-scroller-date-plain",
                                            fraction: scenario.name == "session-grid-scroller-date-undated" ? 1 : 0.42)
                    }
                    if scenario.name == "help-search" {
                        let field = try XCTUnwrap(OffscreenCapture.descendants(of: controller.view).compactMap { $0 as? NSSearchField }.first)
                        field.stringValue = "zoom"
                        XCTAssertTrue(field.sendAction(field.action, to: field.target))
                    }
                    if ["sheet-export-xmp-failure", "help-search"].contains(scenario.name) {
                        Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(200))
                            let root = controller.view.window?.attachedSheet?.contentView ?? controller.view
                            for scroll in OffscreenCapture.descendants(of: root).compactMap({ $0 as? NSScrollView }) {
                                guard let document = scroll.documentView else { continue }
                                document.scroll(NSPoint(x: 0, y: document.isFlipped ? document.bounds.maxY : 0))
                                scroll.reflectScrolledClipView(scroll.contentView)
                            }
                        }
                    }
                    if live {
                        switch scenario.name {
                        case "popover-sort": fixture.store.isSortPresented = true
                        case "popover-filter", "popover-filter-rtl": fixture.store.isFilterPresented = true
                        case "sheet-rename": fixture.store.isRenamePresented = true
                        case "sheet-organize": fixture.store.isOrganizePresented = true
                        default:
                            // Every `Fixture.sheet` scenario, not a hand-kept list.
                            if surface.presentsSheet { fixture.sheetPresentation.isPresented = true }
                        }
                    }
                }
                if live, #available(macOS 14.4, *) {
                    try await LiveCapture.capture(controller, size: surface.size, title: "Louppe",
                        appearance: appearance, to: output.appendingPathComponent(file), requiresToolbar: surface.requiresToolbar,
                        presentation: scenario.name.hasPrefix("popover-") ? .popover
                            : scenario.name.hasPrefix("sheet-") || scenario.name.hasPrefix("dialog-") ? .sheet : .window,
                        prepare: prepare)
                } else {
                    try await OffscreenCapture.capture(controller, size: surface.size, title: scenario.name,
                        appearance: appearance, to: output.appendingPathComponent(file), requiresToolbar: surface.requiresToolbar,
                        usesWindowServer: scenario.name.hasPrefix("session-map-") || scenario.name.hasPrefix("session-photos-item-")
                            || scenario.name == "session-gallery-video-info") { controller in
                        try prepare(controller)
                        // A download shows its progress only when it is slow.
                        if scenario.name.hasPrefix("session-photos-item-") { try await Task.sleep(for: .seconds(1)) }
                        if scenario.name.hasPrefix("session-map-") {
                            try await MapCapture.compose(fixture.store, scenario: scenario.name)
                        }
                    }
                }
                if scenario.name == "session-photos-portrait" || scenario.name.hasPrefix("dialog-photos-delete") {
                    await fixture.closePortrait()
                }
                if scenario.name.hasPrefix("session-gallery-video") { fixture.store.videoPlayback.stop() }
                await fixture.photosItemSession?.stop()

                entries.append((file, scenario.name, scenario.description, appearance.rawValue))
            }
            if let pair {
                let file = "pair-\(pair[0])-\(pair[1])-\(appearance.rawValue)\(live ? "-live-active" : "").png"
                try writePair(pair, appearance: appearance, live: live, output: output, file: file)
                entries.append((file, "\(pair[0]) + \(pair[1])", "Top-aligned comparison of two production surfaces.", appearance.rawValue))
            }
        }
        let frontmostAfter = NSWorkspace.shared.frontmostApplication?.processIdentifier
        // Alex may change applications during a run. Log the evidence without treating
        // his own app switch as a capture failure; the per-window fuse is authoritative.
        print("CAPTURE FRONTMOST before=\(frontmostBefore ?? -1) after=\(frontmostAfter ?? -1) unchanged=\(frontmostBefore == frontmostAfter)")
        if live { XCTAssertEqual(frontmostBefore, frontmostAfter, "Live capture did not restore foreground ownership") }
        XCTAssertFalse(NSApp.isActive)
        XCTAssertTrue(NSApp.windows.filter(\.isVisible).allSatisfy { window in
            NSScreen.screens.allSatisfy { !$0.frame.intersects(window.frame) }
        }, "Capture left a visible test window on a display")
        print("CAPTURE TEARDOWN: no visible test windows intersect any display")
        let warning = live
            ? "Live, active window. Window-server capture of this test process only, including native toolbar popovers and sheets."
            : "Offscreen captures show the inactive window appearance (grey traffic lights, muted selection). Use them for layout review only, never for Store, website or README images."
        let notes = live
            ? "Generated disposable fixtures only. Real on-screen containers, bridged session toolbar, 2× pixels. Settings show the top of each scrollable pane."
            : "Generated disposable fixtures only. Settings show the top of each scrollable pane. Native Liquid Glass selected tabs can cache as black pills offscreen, obscuring the selected tab label; pane content remains visible."
        try "\(warning)\n\n\(metadata)\n\n\(notes)\n".write(to: output.appendingPathComponent("README.txt"), atomically: true, encoding: .utf8)
        let cards = entries.map { entry in
            "<figure><a href=\"\(entry.file)\"><img loading=\"lazy\" src=\"\(entry.file)\" alt=\"\(entry.name) \(entry.appearance)\"></a><figcaption><strong>\(entry.name) · \(entry.appearance)</strong><p>\(entry.description)</p></figcaption></figure>"
        }.joined(separator: "\n")
        let html = """
        <!doctype html><html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
        <title>Louppe \(live ? "live, active window" : "offscreen layout") captures</title><style>body{font:15px system-ui;margin:24px;background:#eee;color:#222}main{display:grid;grid-template-columns:repeat(auto-fit,minmax(360px,1fr));gap:20px}figure{margin:0;padding:12px;background:white;border-radius:8px}img{width:100%;height:auto}figcaption{margin-top:10px}p{line-height:1.4}pre{white-space:pre-wrap}</style>
        <h1>Louppe layout captures</h1><p>\(warning)</p><pre>\(metadata)</pre><p>\(notes)</p><main>\(cards)</main></html>
        """
        try html.write(to: output.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
    }

    private func selectSettingsTab(_ tab: Int?, in controller: NSViewController) throws {
        guard let tab, tab != 0 else { return }
        let root = controller.view.window?.contentView?.superview ?? controller.view
        let views = OffscreenCapture.descendants(of: root)
        if let tabs = views.compactMap({ $0 as? NSTabView }).first {
            XCTAssertEqual(tabs.tabViewItems.count, 3)
            tabs.selectTabViewItem(at: tab)
        } else {
            // Newer macOS hosts TabView pages in a native title-bar segmented control.
            let selector = try XCTUnwrap(views.compactMap { $0 as? NSSegmentedControl }
                .first { $0.segmentCount == 3 })
            selector.selectedSegment = tab
            XCTAssertTrue(selector.sendAction(selector.action, to: selector.target),
                          "Settings tab selection action did not reach SwiftUI")
        }
    }

    private static func matches(_ name: String, pattern: String) -> Bool {
        let regex = "^" + pattern.components(separatedBy: "*").map(NSRegularExpression.escapedPattern(for:)).joined(separator: ".*") + "$"
        return name.range(of: regex, options: .regularExpression) != nil
    }

    private func repositoryMetadata() throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        func git(_ arguments: [String]) throws -> String {
            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            task.arguments = ["-C", root.path] + arguments
            let pipe = Pipe()
            task.standardOutput = pipe
            try task.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            task.waitUntilExit()
            guard task.terminationStatus == 0 else { throw CaptureError.metadata }
            return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines)
        }
        let sha = try git(["rev-parse", "HEAD"])
        let count = try git(["status", "--short"]).split(separator: "\n").count
        return "Commit: \(sha)\nGit status --short: \(count) entries (\(count == 0 ? "clean" : "dirty"))"
    }

    private func writePair(_ pair: [String], appearance: OffscreenCapture.Appearance, live: Bool, output: URL, file: String) throws {
        let images = try pair.map { name in
            try XCTUnwrap(NSImage(contentsOf: output.appendingPathComponent("\(name)-\(appearance.rawValue)\(live ? "-live-active" : "").png")))
        }
        let gap: CGFloat = 16
        let header: CGFloat = 32
        let size = CGSize(width: images[0].size.width + images[1].size.width + gap * 3,
                          height: max(images[0].size.height, images[1].size.height) + header + gap * 2)
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil,
            pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        bitmap.size = size
        let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: bitmap))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        // NSGraphicsContext already maps bitmap.size points to its 2× pixels.
        (appearance == .dark ? NSColor(calibratedWhite: 0.12, alpha: 1) : .white).setFill()
        NSRect(origin: .zero, size: size).fill()
        var x = gap
        for (index, image) in images.enumerated() {
            let y = size.height - gap - header - image.size.height
            image.draw(in: NSRect(x: x, y: y, width: image.size.width, height: image.size.height))
            (pair[index] as NSString).draw(at: NSPoint(x: x, y: size.height - gap - 19), withAttributes: [
                .font: NSFont.systemFont(ofSize: 12, weight: .medium),
                .foregroundColor: appearance == .dark ? NSColor.white : NSColor.black
            ])
            x += image.size.width + gap
        }
        NSGraphicsContext.restoreGraphicsState()
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: output.appendingPathComponent(file), options: .atomic)
    }

    private enum CaptureError: Error { case invalidSelection(String), metadata }

    @MainActor
    private final class Fixture {
        func dismissibleBanner(width: CGFloat) -> Surface {
            let view = StatusBanner(systemImage: "arrow.triangle.2.circlepath",
                dismissal: .init(label: "Dismiss notification", action: {})) {
                    Text("Saved decisions for 12 files need checking. You can keep reviewing; previous decisions are preserved.")
                } actions: { Button("Check and Restore…") {} }
            return Surface(view: AnyView(view.frame(width: width, height: 240, alignment: .top)), size: CGSize(width: width, height: 240))
        }

        func adaptiveActions(width: CGFloat) -> Surface {
            func text(_ key: String) -> String { L10n.render(.init(stringLiteral: key), language: "pt") }
            let view = VStack(spacing: 0) {
                StatusBanner(systemImage: "exclamationmark.triangle.fill", emphasis: .warning) {
                    Text(text("Some interrupted files are still untouched."))
                } actions: {
                    Button(text("Keep Files As They Are")) {}
                    Button(text("Retry Recovery")) {}
                }
                SheetForm(title: text("Rename Files")) {
                    Text(text("Export copies by default. Move transfers originals and cannot be undone. Rename and Organize change file names or locations only after confirmation."))
                } actions: {
                    SheetActions {
                        Button(text("Keep Files As They Are")) {}
                    } trailing: {
                        SheetCancelButton(text("Done")) {}
                        SheetPrimaryButton(text("Rename Files"), runsOnReturn: false) {}
                    }
                }
            }.localizedInterface(language: "pt")
                .frame(width: width, height: 400)
            return Surface(view: AnyView(view), size: CGSize(width: width, height: 400))
        }

        let sheetPresentation = CaptureSheetPresentation()
        let root: URL
        let media: URL
        let defaults: UserDefaults
        let store: SessionStore
        private let photosLibrary = CapturePhotosLibrary()
        var items: [PhotoItem] = []
        var drives: ConnectedDrivesStore?
        var portraitFixture: PhotosVideoFixture?
        private var photosFixture: LazyPhotosFixture?
        var photosItemSession: PhotosMediaSession?
        var portraitLease: PhotosOriginalLease?
        private var measuringHosts: [NSView] = []
        #if !APP_STORE
        private let updater = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: nil, userDriverDelegate: nil)
        #endif

        func sheet<Content: View>(_ content: Content) -> Surface {
            guard ProcessInfo.processInfo.environment["LOUPPE_CAPTURE_LIVE"] == "1" else {
                // The sheet's own size, so fitted progress and result steps
                // show the height the presented sheet takes.
                // The measuring host stays alive with the fixture: its
                // disappearance would end the sheet's Export flow.
                let measuring = NSHostingView(rootView: content)
                measuringHosts.append(measuring)
                let fitting = measuring.fittingSize
                return Surface(view: AnyView(content), size: fitting.width > 0 && fitting.height > 0
                    ? fitting : CGSize(width: 680, height: 650))
            }
            return Surface(view: AnyView(CaptureSheetHost(presentation: sheetPresentation, store: store, content: AnyView(content))),
                    size: CGSize(width: 1280, height: 800), requiresToolbar: true, presentsSheet: true)
        }

        init() throws {
            root = URL(fileURLWithPath: "/private/tmp", isDirectory: true).appendingPathComponent("Louppe-Capture-\(UUID())", isDirectory: true)
            media = root.appendingPathComponent("Disposable photos", isDirectory: true)
            try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
            // Registration is volatile. Captures do not edit preference bindings.
            defaults = try XCTUnwrap(UserDefaults(suiteName: "Louppe.Capture.\(UUID())"))
            defaults.register(defaults: ["louppe.showQuickStart": false, CameraQualityWarningPreferences.Keys.isEnabled: false,
                ReviewPreferences.Keys.advancesAfterDecision: false])
            store = SessionStore(
                persistence: SessionPersistence(backupDirectory: root.appendingPathComponent("Backups")),
                photosDecisions: PhotosReviewDecisions(directory: root.appendingPathComponent("Decisions")),
                photosLibrary: photosLibrary,
                operationJournalDirectory: root.appendingPathComponent("Journals"), reviewDefaults: defaults,
                pinnedFolders: PinnedFoldersStore(storageDirectory: root.appendingPathComponent("Pins"), observesSystemChanges: false),
                archiveNavigationPersistence: ArchiveNavigationPersistence(fileURL: root.appendingPathComponent("Navigation.json")))
            for index in 0..<9 {
                let name = String(format: "PHOTO_%04d.png", index + 1)
                let url = media.appendingPathComponent(name)
                let data = try Self.image(index: index)
                try data.write(to: url)
                items.append(PhotoItem(id: name, primaryURL: url, pairedURL: nil,
                    captureDate: Date(timeIntervalSince1970: 1_792_440_000 + Double(index) * 60),
                    cameraModel: "Synthetic camera", lensModel: "23 mm fixture lens", aperture: 5.6,
                    shutterSpeed: 1.0 / 250, iso: 200, fileSize: Int64(data.count),
                    rating: index % 3 == 0 ? .yes : index % 3 == 1 ? .no : .undecided,
                    starRating: index % 3 == 0 ? .four : nil, colorLabel: index == 0 ? .purple : nil))
            }
            let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            let video = repository.appendingPathComponent("Tests/Fixtures/AccessibilityMedia/captioned-described.mov")
            let videoURL = media.appendingPathComponent("VIDEO_001.mov")
            try FileManager.default.copyItem(at: video, to: videoURL)
            items.append(PhotoItem(id: "VIDEO_001.mov", primaryURL: videoURL, pairedURL: nil,
                captureDate: Date(timeIntervalSince1970: 1_792_441_000), cameraModel: "Synthetic camera", lensModel: nil,
                mediaKind: .video, duration: 8, videoDimensions: CGSize(width: 640, height: 360),
                videoIsPlayable: true, fileSize: 1))
        }

        /// Menus and dialogs are not drawn offscreen, so their real contents are laid out in a view.
        func photosDeletion(_ mode: CleanUpMode, locked: Set<String> = [], bursts: [String: Set<String>] = [:]) async throws -> Surface {
            let fixture = try LazyPhotosFixture()
            photosFixture = fixture
            await fixture.deletion.set(locked: locked, bursts: bursts)
            let store = fixture.store()
            await store.photosBrowser.load()
            store.openPhotosSelection()
            try await settle { store.items.count == 2_003 && !store.isFileOperationRunning }
            for index in 0..<7 { store.rate(.no, at: index) }
            store.setSelection([0, 1, 2, 3])
            store.cleanUpScope = mode == .selection ? .selected : .all
            store.requestCleanUp(mode)
            try await settle { store.photosDeletionPlan != nil }
            let plan = try XCTUnwrap(store.photosDeletionPlan)
            let view = HStack(alignment: .top, spacing: 32) {
                VStack(alignment: .leading, spacing: 8) { CleanUpMenuItems(store: store) }
                    .buttonStyle(.plain).frame(width: 250)
                VStack(spacing: 12) {
                    Text(plan.title).font(.headline)
                    Text(store.photosDeletionMessage(plan)).font(.callout)
                    Button(L10n.text("Delete"), role: .destructive) {}
                    Button(L10n.text("Cancel"), role: .cancel) {}
                }
                .multilineTextAlignment(.center).frame(width: 300)
            }
            .padding(32).background(Color(nsColor: .windowBackgroundColor))
            return Surface(view: AnyView(view), size: NSHostingView(rootView: view).fittingSize)
        }

        /// An opened review of a made-up library: 20 photos, 4 videos, some with a place.
        func photosReview(downloads: Bool = true) async throws -> SessionStore {
            let fixture = try LazyPhotosFixture(inventory: CapturePhotosInventory())
            photosFixture = fixture
            let store = fixture.store()
            store.setPhotosDownloads(allowed: downloads)
            await store.photosBrowser.load()
            store.openPhotosSelection()
            try await settle { store.items.count == 24 && !store.isFileOperationRunning }
            for index in 0..<8 { store.rate(index % 3 == 1 ? .no : .yes, at: index) }
            store.setIndex(0)
            store.viewMode = .grid
            store.showMetadataPanel = true
            return store
        }

        private func settle(_ done: () -> Bool) async throws {
            for _ in 0..<500 where !done() { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertTrue(done())
        }

        func photosPortrait(scanFails: Bool = false) async throws -> Surface {
            let fixture = try PhotosVideoFixture(scanVideo: { url in
                scanFails ? VideoScanInfo(duration: nil, dimensions: nil, codec: nil, frameRate: nil,
                    isPlayable: false, extractionSucceeded: false) : VideoMetadataExtractor.scanInfo(for: url)
            })
            portraitFixture = fixture
            let batch = try fixture.batch()
            let lease = try await fixture.session.original(for: XCTUnwrap(batch.reviewItems?.first))
            portraitLease = lease
            items = [lease.item]
            ready(mode: .gallery)
            return Surface(view: AnyView(SessionView(store: store)),
                size: CGSize(width: 1280, height: 800), requiresToolbar: true)
        }

        enum PhotosItemState { case fit, zoomLoading, zoom, zoomInICloud, offline, missing, grid, video, videoLoading }

        /// Made-up Apple Photos items from a provider that never asks Photos.
        func photosItem(_ state: PhotosItemState, size: CGSize = CGSize(width: 1280, height: 800)) async throws -> Surface {
            let allowed = ![.zoomInICloud, .missing, .grid].contains(state)
            let provider = CapturePhotosMedia(missing: state == .missing ? [0] : state == .grid ? [1, 3, 5, 7] : [],
                                              holdsOriginals: state == .zoomLoading || state == .videoLoading,
                                              isOffline: state == .offline)
            let session = PhotosMediaSession(provider: provider, folder: root.appendingPathComponent("Photos"))
            photosItemSession = session
            await session.setNetwork(allowed)
            store.setPhotosDownloads(allowed: allowed)
            let isVideo = state == .video || state == .videoLoading
            items = (0..<9).map { index in
                let name = isVideo && index == 0 ? "IMG_0001.MOV" : String(format: "IMG_%04d.JPG", index + 1)
                return PhotoItem(primaryFile: PhotoFile(id: "asset-\(index)", url: media.appendingPathComponent(name),
                    captureDate: Date(timeIntervalSince1970: 1_792_440_000 + Double(index) * 60),
                    cameraModel: nil, lensModel: nil, mediaKind: isVideo && index == 0 ? .video : .photo, fileSize: 0,
                    photosMedia: PhotosMediaReference(assetID: "asset-\(index)", session: session)))
            }
            ready(mode: state == .grid ? .grid : .gallery)
            store.setIndex(0)
            switch state {
            case .zoomLoading, .zoom, .zoomInICloud, .offline: store.zoomToActual(at: NormalizedImagePosition(x: 0.4, y: 0.6))
            case .videoLoading: store.photosVideoToPlay = store.currentItem?.contentRevision
            default: break
            }
            return Surface(view: AnyView(SessionView(store: store)), size: size, requiresToolbar: true)
        }

        /// A white 640 × 360 movie selected in Gallery, before the fixture photos.
        func brightVideo() throws -> Surface {
            let url = media.appendingPathComponent("WHITE_VIDEO.mov")
            try Self.writeWhiteMovie(to: url, size: CGSize(width: 640, height: 360))
            let video = PhotoItem(id: url.lastPathComponent, primaryURL: url, pairedURL: nil,
                captureDate: Date(timeIntervalSince1970: 1_792_439_000), cameraModel: "Synthetic camera", lensModel: nil,
                mediaKind: .video, duration: 1, videoDimensions: CGSize(width: 640, height: 360),
                videoIsPlayable: true, fileSize: 1)
            items = [video] + items.prefix(items.count - 1)
            ready(mode: .gallery)
            store.setIndex(0)
            return Surface(view: AnyView(SessionView(store: store)),
                size: CGSize(width: 1280, height: 800), requiresToolbar: true)
        }

        /// A made-up X-T50 movie. Its file is a white stand-in, so its facts are given.
        func cameraMovie() throws -> Surface {
            let url = media.appendingPathComponent("DSCF0042.MOV")
            try Self.writeWhiteMovie(to: url, size: CGSize(width: 640, height: 360))
            let video = PhotoItem(id: url.lastPathComponent, primaryURL: url, pairedURL: nil,
                captureDate: Date(timeIntervalSince1970: 1_792_439_000), cameraModel: "X-T50", lensModel: "XF23mmF2 R WR",
                filmSimulation: .classicChrome, aperture: 2.8, shutterSpeed: 1.0 / 50, iso: 640,
                mediaKind: .video, duration: 42, videoDimensions: CGSize(width: 6240, height: 3510), videoCodec: "HEVC",
                videoFrameRate: 29.97, videoIsPlayable: true, fileSize: 1_048_000_000,
                location: PhotoGPSCoordinate(latitude: 55.676, latitudeRef: nil, longitude: 12.568, longitudeRef: nil))
            VideoMetadataExtractor.detailsForTesting.withLock {
                $0[url] = VideoDetails(
                    camera: MovieCameraDetails(cameraModel: "X-T50", lensModel: "XF23mmF2 R WR", aperture: 2.8,
                        shutterSpeed: 1.0 / 50, iso: 640, focalLength: 23, exposureCompensation: 1.0 / 3,
                        isWhiteBalanceAutomatic: true, filmSimulation: .classicChrome,
                        pictureProfile: "F-Log2", microphone: "Stereo VideoMic"),
                    color: "Rec. 2020", bitRate: 200_000_000,
                    audio: .init(codec: "Linear PCM", sampleRate: 48_000, bitDepth: 16, channels: 4, tracks: 1))
            }
            items = [video] + items.prefix(items.count - 1)
            ready(mode: .gallery)
            store.setIndex(0)
            return Surface(view: AnyView(SessionView(store: store)),
                size: CGSize(width: 1280, height: 1100), requiresToolbar: true)
        }

        func videoTransport(width: CGFloat) throws -> Surface {
            let backdrop = try XCTUnwrap(NSImage(contentsOf: items[0].primaryURL))
            let video = try XCTUnwrap(items.last { $0.mediaKind == .video })
            let view = ZStack(alignment: .bottom) {
                Image(nsImage: backdrop).resizable().scaledToFill().frame(width: width, height: 260).clipped()
                GalleryMediaTransportView(item: video, playback: VideoPlaybackController(),
                    isScrubbing: .constant(false), scrubPosition: .constant(0),
                    volume: .constant(1), isMuted: .constant(false), compact: false)
                    .padding(18)
            }
            return Surface(view: AnyView(view.clipped()), size: CGSize(width: width, height: 260))
        }

        func photosChooser(dated: Bool = false, denied: Bool = false) async -> Surface {
            ready(mode: .gallery)
            await photosLibrary.setAuthorizationDenied(denied)
            if dated {
                store.photosBrowser.query.startDate = Date(timeIntervalSince1970: 1_791_676_800)
                store.photosBrowser.query.endDate = Date(timeIntervalSince1970: 1_792_540_800)
            }
            await store.photosBrowser.load()
            return sheet(PhotosLibraryView(store: store, browser: store.photosBrowser))
        }

        func closePortrait() async {
            store.videoPlayback.stop()
            await portraitLease?.close()
            portraitLease = nil
            await portraitFixture?.session.stop()
            portraitFixture?.remove()
            photosFixture?.remove()
            portraitFixture = nil
        }

        func audioAlternatives(fallback: Bool = false) async throws -> Surface {
            let repository = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            let source = repository.appendingPathComponent("Tests/Fixtures/AudioTrackSelection/alternate-levels.mov")
            let url = media.appendingPathComponent("ALTERNATE_AUDIO.mov")
            try FileManager.default.copyItem(at: source, to: url)
            if fallback { try await addDefaultAudioFallback(to: url) }
            let values = try url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            items = [PhotoItem(id: url.path, primaryURL: url, pairedURL: nil, captureDate: nil,
                cameraModel: nil, lensModel: nil, mediaKind: .audio, duration: 1,
                audioIsPlayable: true, primaryModificationDate: values.contentModificationDate,
                fileSize: Int64(try XCTUnwrap(values.fileSize)))]
            ready(mode: .gallery)
            return Surface(view: AnyView(SessionView(store: store)),
                size: CGSize(width: 1280, height: 800), requiresToolbar: true)
        }

        func ready(mode: ViewMode) {
            store.items = items
            store.phase = .ready
            store.isGroupingEnabled = false
            store.rebuildDerivedDataForTesting(sourceFolder: media)
            store.viewMode = mode
            store.showBrowser = true
            store.showMetadataPanel = true
        }

        /// A made-up trip in the map view, after `change` has set it up.
        func map(asksFirst: Bool = false, _ change: (SessionStore) -> Void) throws -> Surface {
            items = try MapCapture.trip(in: media)
            ready(mode: .map)
            store.showMetadataPanel = false
            store.setIndex(0)
            for index in store.items.indices where index % 4 != 3 { store.rate(index % 5 == 2 ? .no : .yes, at: index) }
            if !asksFirst { store.mapReview.allowAppleMaps() }
            change(store)
            return Surface(view: AnyView(SessionView(store: store)), size: CGSize(width: 1280, height: 800), requiresToolbar: true)
        }

        /// Picks scenarios: turn the fixture's No items into Unmarked.
        func clearNoDecisions() {
            for index in store.items.indices where store.items[index].rating == .no {
                store.rate(.no, at: index)
            }
            store.setIndex(0)
        }

        /// One archive for the opening/Ready pair: "Portraits" is the
        /// remembered folder. Ready comes from a real scan; the opening shows
        /// the same files through a verified scope, as a large archive would.
        func rememberedFolder(ready: Bool, mode: ViewMode, showsFolders: Bool = true, width: CGFloat = 1280) async throws -> Surface {
            let photos = items.filter { $0.mediaKind == .photo }
            for (folder, range) in [("Portraits", 0..<6), ("Ceremony", 6..<9)] {
                let directory = media.appendingPathComponent(folder, isDirectory: true)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                for item in photos[range] {
                    try FileManager.default.moveItem(at: item.primaryURL,
                        to: directory.appendingPathComponent(item.primaryURL.lastPathComponent))
                }
            }
            try FileManager.default.removeItem(at: media.appendingPathComponent("VIDEO_001.mov"))
            store.showBrowser = showsFolders
            store.showMetadataPanel = true
            let folder = media.appendingPathComponent("Portraits", isDirectory: true)
            if ready {
                store.openFolder(media)
                let deadline = ContinuousClock.now + .seconds(20)
                while ContinuousClock.now < deadline {
                    if case .ready = store.phase, !store.isSessionTransitioning { break }
                    try await Task.sleep(for: .milliseconds(15))
                }
                guard case .ready = store.phase else { throw CaptureError.invalidSelection("Folder fixture did not open") }
                store.isGroupingEnabled = false
                store.viewMode = mode
                store.showBrowser = showsFolders
                // What Ready does after a scoped opening.
                store.archiveLeadingPane = .folders
                store.setArchiveExpandedFolders([""])
                store.selectArchiveFolder("Portraits")
                store.setIndex(store.visibleIndices.first ?? 0)
            } else {
                let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
                    .sorted { $0.lastPathComponent < $1.lastPathComponent }
                let inventory = try files.map { url in
                    PhotoItem(primaryFile: PhotoFile(id: "Portraits/" + url.lastPathComponent, url: url,
                        captureDate: nil, cameraModel: nil, lensModel: nil,
                        fileSize: Int64(try Data(contentsOf: url).count),
                        scannedIdentity: try FileOperationJournal.captureIdentity(at: url), metadataIsLoaded: false))
                }
                let scope = OpeningArchiveScope(folderID: "Portraits", includesDescendants: true,
                    directoryIdentity: try FileOperationJournal.captureIdentity(at: folder))
                store.presentOpeningSessionForTesting(OpeningSessionState(snapshot: .init(items: inventory),
                    viewMode: mode, sourceAccess: nil, scope: scope), folder: media,
                    progress: .init(stage: .metadata, completed: 12_350, total: 16_848))
            }
            return Surface(view: AnyView(SessionView(store: store)), size: CGSize(width: width, height: 800), requiresToolbar: true)
        }

        /// A real scan whose listings also report folders, or files where
        /// `path` has an extension, with an unpaired surrogate in the name;
        /// APFS refuses to create such names.
        func leftOut(_ paths: [String]) async throws -> Surface {
            defer { FolderScanner.extraEntriesForTesting.removeAll() }
            leaveOut(paths)
            store.openFolder(media)
            let deadline = ContinuousClock.now + .seconds(20)
            while ContinuousClock.now < deadline {
                if case .ready = store.phase, !store.isSessionTransitioning { break }
                try await Task.sleep(for: .milliseconds(15))
            }
            guard case .ready = store.phase, store.leftOut.count == paths.count else {
                throw CaptureError.invalidSelection("Left-out folder fixture did not open")
            }
            store.isGroupingEnabled = false
            store.viewMode = .grid
            store.showBrowser = false
            store.showMetadataPanel = false
            return Surface(view: AnyView(RootView(store: store)), size: CGSize(width: 1280, height: 800), requiresToolbar: true)
        }

        func leaveOut(_ paths: [String]) {
            for (parent, group) in Dictionary(grouping: paths, by: { ($0 as NSString).deletingLastPathComponent }) {
                let directory = media.appendingPathComponent(parent, isDirectory: true)
                try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                FolderScanner.extraEntriesForTesting.set(group.map { path in
                    let ext = (path as NSString).pathExtension
                    let name = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
                    return (Array(name.utf8) + [0xED, 0xA0, 0x80] + Array((ext.isEmpty ? "photos" : ".\(ext)").utf8),
                            Int32(ext.isEmpty ? DT_DIR : DT_REG))
                }, in: directory)
            }
        }

        /// A filename-only session with a decision for a file that isn't there.
        func writeOlderSession(recordedIn path: String, includesPresentFile: Bool = true) throws {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let names = (includesPresentFile ? ["PHOTO_0001.png"] : []) + ["Wedding/PHOTO_0100.png"]
            try encoder.encode(SessionFile(version: 2, sourcePath: path, scannedAt: Date(timeIntervalSince1970: 1),
                entries: names.map { SessionEntry(filename: $0, pairedFilename: nil, rating: Rating.yes.rawValue, ratedAt: nil) }))
                .write(to: SessionPersistence.sidecarURL(for: media))
        }

        func wait(until condition: () -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(20)
            while !condition() {
                guard ContinuousClock.now < deadline else { throw CaptureError.invalidSelection("Fixture did not reach its state") }
                try await Task.sleep(for: .milliseconds(15))
            }
        }

        /// A real scan of nested folders, so the native outline and its
        /// counts come from production indexing. "Ceremony" is all decided.
        func decidedFolders() async throws -> Surface {
            let template = items[0].primaryURL
            for (folder, count) in [("Ceremony", 3), ("Portraits", 4), ("Portraits/Outdoor", 2)] {
                let directory = media.appendingPathComponent(folder, isDirectory: true)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                for index in 1...count {
                    try FileManager.default.copyItem(at: template,
                        to: directory.appendingPathComponent(String(format: "IMG_%04d.png", index)))
                }
            }
            store.openFolder(media)
            let deadline = ContinuousClock.now + .seconds(20)
            while ContinuousClock.now < deadline {
                if case .ready = store.phase, !store.isSessionTransitioning { break }
                try await Task.sleep(for: .milliseconds(15))
            }
            guard case .ready = store.phase else { throw CaptureError.invalidSelection("Folder fixture did not open") }
            for (offset, index) in store.items.indices.filter({ store.items[$0].primaryFile.id.hasPrefix("Ceremony/") }).enumerated() {
                store.rate(offset == 1 ? .no : .yes, at: index)
            }
            store.isGroupingEnabled = false
            store.viewMode = .gallery
            store.showBrowser = true
            store.archiveLeadingPane = .folders
            store.setArchiveExpandedFolders(["", "Portraits"])
            store.selectArchiveFolder("Ceremony")
            return Surface(view: AnyView(SessionView(store: store)), size: CGSize(width: 1280, height: 800), requiresToolbar: true)
        }

        func sortedCollection(mode: ViewMode, direction: LayoutDirection) throws -> Surface {
            let template = items[0].primaryURL
            items = try (0..<40).map { index in
                let name = String(format: "REVIEW_%03d.png", index)
                let url = media.appendingPathComponent(name)
                try FileManager.default.copyItem(at: template, to: url)
                return PhotoItem(id: name, primaryURL: url, pairedURL: nil, captureDate: nil,
                                 cameraModel: nil, lensModel: nil, fileSize: 1)
            }
            ready(mode: mode)
            store.sort = PhotoSort(key: .name, ascending: true)
            store.setIndex(20)
            return Surface(view: AnyView(SessionView(store: store).environment(\.layoutDirection, direction)),
                           size: CGSize(width: 1280, height: 800), requiresToolbar: true)
        }

        /// Mixed aspect ratios with every Browser badge: portraits are the
        /// narrowest fitted frames that must still hold stars, label and decision.
        /// The filmstrip with every cue rule on. The 2:3 portrait is half white,
        /// half black at ISO 12,800 and 1/2 s (four cues); the video runs an hour.
        func filmstripWithCues(direction: LayoutDirection, mode: ViewMode = .gallery) async throws -> Surface {
            let surface = try filmstrip(direction: direction, mode: mode, cues: true)
            var preferences = store.qualityCuePreferences
            preferences.isEnabled = true
            preferences.isHighISOEnabled = true
            preferences.isSlowShutterEnabled = true
            preferences.isHighlightClippingEnabled = true
            preferences.isShadowClippingEnabled = true
            store.updateQualityCuePreferences(preferences)
            store.startQualityCueAnalysis()
            let portrait = try XCTUnwrap(store.items.first { $0.id.hasSuffix("_PORTRAIT.png") })
            let deadline = ContinuousClock.now + .seconds(20)
            while store.qualityCues(for: portrait).count < 4, ContinuousClock.now < deadline {
                store.prioritizeQualityCues(for: portrait)
                try await Task.sleep(for: .milliseconds(50))
            }
            XCTAssertEqual(store.qualityCues(for: portrait).count, 4)
            return surface
        }

        /// Eight 9:16 photos with stars and a label; every other one is shot
        /// at ISO 12,800 and 1/2 s (two cues), the rest raise none.
        func phoneStrip(direction: LayoutDirection) async throws -> Surface {
            let labels = PhotoColorLabel.allCases
            let stars = StarRating.allCases
            items = try (0..<8).map { index in
                let name = String(format: "PHONE_%02d.png", index + 1)
                let url = media.appendingPathComponent(name)
                let data = try Self.image(index: index, size: CGSize(width: 506, height: 900))
                try data.write(to: url)
                let cued = index.isMultiple(of: 2)
                return PhotoItem(id: name, primaryURL: url, pairedURL: nil,
                    captureDate: Date(timeIntervalSince1970: 1_792_430_000 + Double(index) * 60),
                    cameraModel: "Synthetic phone", lensModel: nil,
                    shutterSpeed: cued ? 0.5 : 1.0 / 250, iso: cued ? 12_800 : 100, fileSize: Int64(data.count),
                    rating: index % 3 == 0 ? .no : .yes, starRating: stars[index % stars.count],
                    colorLabel: labels[index % labels.count])
            }
            ready(mode: .gallery)
            var preferences = store.qualityCuePreferences
            preferences.isEnabled = true
            preferences.isHighISOEnabled = true
            preferences.isSlowShutterEnabled = true
            preferences.isHighlightClippingEnabled = false
            preferences.isShadowClippingEnabled = false
            store.updateQualityCuePreferences(preferences)
            store.startQualityCueAnalysis()
            let cued = store.items.filter { $0.iso == 12_800 }
            let deadline = ContinuousClock.now + .seconds(20)
            while cued.contains(where: { store.qualityCues(for: $0).count < 2 }), ContinuousClock.now < deadline {
                cued.forEach { store.prioritizeQualityCues(for: $0) }
                try await Task.sleep(for: .milliseconds(50))
            }
            XCTAssertTrue(cued.allSatisfy { store.qualityCues(for: $0).count == 2 })
            XCTAssertTrue(store.items.filter { $0.iso != 12_800 }.allSatisfy { store.qualityCues(for: $0).isEmpty })
            store.setIndex(1)
            return Surface(view: AnyView(SessionView(store: store).environment(\.layoutDirection, direction)),
                           size: CGSize(width: 1280, height: 800), requiresToolbar: true)
        }

        /// `gridSizeSteps`: how many ⌘− steps below Grid's default size;
        /// `whiteVideo`: the video's frames are pure white (Play over a bright frame).
        func filmstrip(direction: LayoutDirection, mode: ViewMode = .gallery, cues: Bool = false,
                       gridSizeSteps: Int = 2, whiteVideo: Bool = false) throws -> Surface {
            let shapes: [(String, CGSize, Rating, StarRating?, PhotoColorLabel?)] = [
                ("LANDSCAPE", CGSize(width: 900, height: 600), .yes, .four, .purple),
                ("PORTRAIT", CGSize(width: 600, height: 900), .yes, .five, .red),
                ("PORTRAIT_4x5", CGSize(width: 720, height: 900), .no, .three, .green),
                ("PHONE", CGSize(width: 506, height: 900), .yes, .two, .yellow),
                ("SQUARE", CGSize(width: 800, height: 800), .undecided, .one, .blue),
                ("PANORAMA", CGSize(width: 1600, height: 400), .yes, .five, .purple),
            ]
            var result: [PhotoItem] = []
            for (index, shape) in shapes.enumerated() {
                let name = String(format: "%02d_%@.png", index + 1, shape.0)
                let url = media.appendingPathComponent(name)
                let clipped = cues && shape.0 == "PORTRAIT"
                let data = try clipped ? Self.clippedImage(size: shape.1) : Self.image(index: index, size: shape.1)
                try data.write(to: url)
                result.append(PhotoItem(id: name, primaryURL: url, pairedURL: nil,
                    captureDate: Date(timeIntervalSince1970: 1_792_430_000 + Double(index) * 60),
                    cameraModel: "Synthetic camera", lensModel: nil,
                    shutterSpeed: clipped ? 0.5 : nil, iso: clipped ? 12_800 : nil, fileSize: Int64(data.count),
                    rating: shape.2, starRating: shape.3, colorLabel: shape.4))
            }
            var video = items[items.count - 1]
            if cues {
                let url = media.appendingPathComponent("PORTRAIT_VIDEO.mov")
                try FileManager.default.copyItem(at: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                    .deletingLastPathComponent().appendingPathComponent("Fixtures/PhotosPortrait/portrait.mov"), to: url)
                video = PhotoItem(id: url.lastPathComponent, primaryURL: url, pairedURL: nil, captureDate: nil,
                                  cameraModel: nil, lensModel: nil, fileSize: 1)
            } else if whiteVideo {
                let url = media.appendingPathComponent("WHITE_VIDEO.mov")
                try Self.writeWhiteMovie(to: url, size: CGSize(width: 640, height: 360))
                video = PhotoItem(id: url.lastPathComponent, primaryURL: url, pairedURL: nil, captureDate: nil,
                                  cameraModel: nil, lensModel: nil, fileSize: 1)
            }
            result.append(PhotoItem(id: video.id, primaryURL: video.primaryURL, pairedURL: nil,
                captureDate: Date(timeIntervalSince1970: 1_792_430_800), cameraModel: nil, lensModel: nil,
                mediaKind: .video, duration: cues ? 3_600 : 8,
                videoDimensions: cues ? CGSize(width: 180, height: 320) : CGSize(width: 640, height: 360),
                videoIsPlayable: true, fileSize: 1, rating: .yes, starRating: .three, colorLabel: cues ? .red : nil))
            let repository = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            let audio = media.appendingPathComponent("AUDIO_001.mov")
            try FileManager.default.copyItem(
                at: repository.appendingPathComponent("Tests/Fixtures/AudioTrackSelection/alternate-levels.mov"), to: audio)
            result.append(PhotoItem(id: audio.lastPathComponent, primaryURL: audio, pairedURL: nil,
                captureDate: Date(timeIntervalSince1970: 1_792_430_900),
                cameraModel: nil, lensModel: nil, mediaKind: .audio, duration: 1, audioIsPlayable: true,
                fileSize: 1, rating: .no))
            items = result + items.prefix(items.count - 1)
            ready(mode: mode)
            store.gridThumbSize = 170 / pow(1.25, CGFloat(gridSizeSteps))
            store.setIndex(1)
            store.setSelection([1, 2])
            return Surface(view: AnyView(SessionView(store: store).environment(\.layoutDirection, direction)),
                           size: CGSize(width: 1280, height: 800), requiresToolbar: true)
        }

        func camera() {
            ready(mode: .gallery)
            store.camera = CameraSession(ConnectedCamera(id: UUID(), name: "X-T50", key: "capture") { FakeCamera([]) }, root: root)
        }

        func welcome(recent: Bool, drives showsDrives: Bool, camera: Bool = false) throws -> Surface {
            if recent {
                store.recentFolders = try ["Disposable photos", "Weekend review", "Studio selects"].map { name in
                    let url = root.appendingPathComponent(name, isDirectory: true)
                    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
                    return url
                }
            }
            let mounted: [ConnectedDrive] = try (showsDrives ? ["CAMERA CARD", "PHOTO ARCHIVE"] : []).enumerated().map { index, name in
                let url = root.appendingPathComponent(name, isDirectory: true)
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
                return ConnectedDrive(id: .init(volumeUUID: "capture-\(index)", mediaUUID: nil,
                    bsdName: "capture\(index)", mountURL: url), name: name,
                    availableBytes: 32_000_000_000, totalBytes: 64_000_000_000, isRemovable: index == 0)
            }
            let drives = ConnectedDrivesStore(loader: { mounted })
            self.drives = drives
            return Surface(view: AnyView(WelcomeView(store: store, availableScreenWidth: 900, connectedDrives: drives,
                                                      connectedCameras: .init(finder: FakeCameraFinder(camera ? ["X-T50"] : [], slow: showsDrives ? [] : ["X-T50"])))),
                           size: CGSize(width: 760, height: 600))
        }

        func denyPhotos() async { await photosLibrary.setAuthorizationDenied(true) }

        func settings() -> AnyView {
            #if APP_STORE
            AnyView(LouppeSettingsView(store: store))
            #else
            AnyView(LouppeSettingsView(store: store, updates: CheckForUpdatesViewModel(updater: updater.updater)))
            #endif
        }

        func cleanUp() {
            drives?.stop()
            store.beginTerminationPreparation()
            try? FileManager.default.removeItem(at: root)
        }

        /// Top half white, bottom half black: highlight and shadow clipping.
        private static func clippedImage(size: CGSize) throws -> Data {
            let image = NSImage(size: size)
            image.lockFocus()
            NSColor.white.setFill()
            NSRect(origin: .zero, size: size).fill()
            NSColor.black.setFill()
            NSRect(x: 0, y: 0, width: size.width, height: size.height / 2).fill()
            image.unlockFocus()
            let bitmap = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation)))
            return try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        }

        /// A one-second ProRes movie whose every frame is pure white.
        static func writeWhiteMovie(to url: URL, size: CGSize) throws {
            let (width, height) = (Int(size.width), Int(size.height))
            let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.proRes422, AVVideoWidthKey: width, AVVideoHeightKey: height,
            ])
            input.expectsMediaDataInRealTime = false
            let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
            ])
            XCTAssertTrue(writer.canAdd(input))
            writer.add(input)
            XCTAssertTrue(writer.startWriting(), "\(String(describing: writer.error))")
            writer.startSession(atSourceTime: .zero)
            for seconds in [0.0, 1.0] {
                while !input.isReadyForMoreMediaData { Thread.sleep(forTimeInterval: 0.005) }
                var buffer: CVPixelBuffer?
                XCTAssertEqual(CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, nil, &buffer),
                               kCVReturnSuccess)
                let frame = try XCTUnwrap(buffer)
                CVPixelBufferLockBaseAddress(frame, [])
                memset(CVPixelBufferGetBaseAddress(frame), 0xFF, CVPixelBufferGetBytesPerRow(frame) * height)
                CVPixelBufferUnlockBaseAddress(frame, [])
                XCTAssertTrue(adaptor.append(frame, withPresentationTime: CMTime(seconds: seconds, preferredTimescale: 600)))
            }
            input.markAsFinished()
            let finished = DispatchSemaphore(value: 0)
            writer.finishWriting { finished.signal() }
            XCTAssertEqual(finished.wait(timeout: .now() + 15), .success)
            XCTAssertEqual(writer.status, .completed, "\(String(describing: writer.error))")
        }

        private static func image(index: Int, size: CGSize = CGSize(width: 900, height: 600)) throws -> Data {
            let image = NSImage(size: size)
            image.lockFocus()
            NSColor(calibratedHue: 0.5 + Double(index) * 0.018, saturation: 0.3, brightness: 0.8, alpha: 1).setFill()
            NSRect(origin: .zero, size: size).fill()
            NSColor(calibratedHue: 0.2 + Double(index) * 0.01, saturation: 0.4, brightness: 0.45, alpha: 1).setFill()
            let x = size.width / 900, y = size.height / 600
            let mountain = NSBezierPath()
            mountain.move(to: .zero)
            mountain.line(to: NSPoint(x: 300 * x, y: CGFloat(440 - index * 8) * y))
            mountain.line(to: NSPoint(x: 580 * x, y: 180 * y))
            mountain.line(to: NSPoint(x: 750 * x, y: 360 * y))
            mountain.line(to: NSPoint(x: size.width, y: 0))
            mountain.close()
            mountain.fill()
            image.unlockFocus()
            let bitmap = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation)))
            return try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        }
    }
}

/// Painted 4,500 × 3,000 photos: small pictures at once, files on request.
private actor CapturePhotosMedia: PhotosMediaProvider {
    private let missing: Set<Int>
    private let holdsOriginals: Bool
    private let isOffline: Bool
    init(missing: Set<Int>, holdsOriginals: Bool, isOffline: Bool) {
        (self.missing, self.holdsOriginals, self.isOffline) = (missing, holdsOriginals, isOffline)
    }

    func pixelSize(assetID: String) -> CGSize? { CGSize(width: 4_500, height: 3_000) }
    func image(assetID: String, pixels: Int, network: Bool,
               progress: @escaping @Sendable (Double) -> Void) throws -> PhotosReviewImage {
        let index = Int(assetID.dropFirst(6)) ?? 0
        guard network || !missing.contains(index) else { throw PhotosRepresentationError.cloud }
        let image = try Self.paint(index, width: pixels)
        return PhotosReviewImage(image: NSImage(cgImage: image, size: .zero), pixels: CGSize(width: image.width, height: image.height))
    }
    func original(assetID: String, destination: URL, maximumBytes: Int64, network: Bool,
                  progress: @escaping @Sendable (Double) -> Void) async throws -> Int64 {
        guard network, !isOffline else { throw PhotosLibraryError.iCloudDownloadRequired }
        if holdsOriginals {
            progress(0.4)
            try await Task.sleep(for: .seconds(60))
        }
        let image = try Self.paint(Int(assetID.dropFirst(6)) ?? 0, width: 4_500)
        let output = try XCTUnwrap(CGImageDestinationCreateWithURL(destination as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(output, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(output))
        return Int64(try destination.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
    }
    func preheat(assetIDs: [String]) {}
    func stop() {}

    /// Hills under a sky, with reeds thin enough to blur in a small picture.
    private static func paint(_ index: Int, width: Int) throws -> CGImage {
        let scale = CGFloat(width) / 4_500, hue = CGFloat(index) * 0.03
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: width * 2 / 3, bitsPerComponent: 8, bytesPerRow: 0,
            space: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.scaleBy(x: scale, y: scale)
        context.setFillColor(NSColor(colorSpace: .sRGB, hue: 0.52 + hue, saturation: 0.3, brightness: 0.85, alpha: 1).cgColor)
        context.fill(CGRect(x: 0, y: 0, width: 4_500, height: 3_000))
        context.setFillColor(NSColor(colorSpace: .sRGB, hue: 0.25 + hue, saturation: 0.4, brightness: 0.45, alpha: 1).cgColor)
        context.addLines(between: [CGPoint(x: 0, y: 0), CGPoint(x: 0, y: 1_500), CGPoint(x: 1_500, y: 2_200),
                                   CGPoint(x: 2_900, y: 900), CGPoint(x: 3_700, y: 1_700), CGPoint(x: 4_500, y: 0)])
        context.fillPath()
        context.setFillColor(NSColor(colorSpace: .sRGB, hue: 0.13, saturation: 0.35, brightness: 0.9, alpha: 1).cgColor)
        for reed in 0..<220 {
            let x = CGFloat(reed) * 20 + CGFloat(reed * 7 % 11)
            context.fill(CGRect(x: x, y: 300, width: 3, height: 700 + CGFloat(reed * 37 % 300)))
        }
        return try XCTUnwrap(context.makeImage())
    }
}

/// A made-up library: captures never ask for or read the real one.
private actor CapturePhotosLibrary: PhotosLibraryClient {
    private var authorizationDenied = false
    func setAuthorizationDenied(_ denied: Bool) { authorizationDenied = denied }
    func access() async -> PhotosLibraryAccess { authorizationDenied ? .notAllowed : .allPhotos }
    func authorize() async throws {
        if authorizationDenied { throw PhotosLibraryError.permissionDenied }
    }
    func albums() async throws -> [PhotosLibraryAlbum] {
        [PhotosLibraryAlbum(id: "fixture", title: "Disposable review album with a long title")]
    }
    func select(_ query: PhotosLibraryQuery) async throws -> PhotosLibrarySnapshot {
        PhotosLibrarySnapshot(id: UUID(), count: 8_013, title: "Fixture library", query: query)
    }
    func prepare(snapshot: PhotosLibrarySnapshot, page: Int, size: Int, allowNetwork: Bool,
                 recorder: PhotosBatchProgressRecorder) async throws -> PhotosReviewBatch {
        throw PhotosLibraryError.empty
    }
    func remove(_ batch: PhotosReviewBatch) async {}
}

private extension CaptureScenariosTests {
    private struct CaptureSheetHost: View {
        @ObservedObject var presentation: CaptureSheetPresentation
        let store: SessionStore
        let content: AnyView

        var body: some View {
            SessionView(store: store)
                .sheet(isPresented: $presentation.isPresented) { content }
        }
    }
}

private extension CaptureScenariosTests {
    @MainActor
    final class CaptureSheetPresentation: ObservableObject {
        @Published var isPresented = false
    }
}

extension CaptureScenariosTests {
    /// The first generated photo, rewritten as a JPEG with camera tags and
    /// optionally GPS, so the Info pair differs only in the GPS block.
    private static func rewriteFirstPhotoAsJPEG(_ fixture: Fixture, gps: Bool) throws {
        let png = fixture.items[0].primaryURL
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(png as CFURL, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let url = png.deletingPathExtension().appendingPathExtension("jpg")
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        var properties: [CFString: Any] = [
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "Synthetic camera"],
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifFNumber: 5.6, kCGImagePropertyExifExposureTime: 1.0 / 250,
                                             kCGImagePropertyExifISOSpeedRatings: [200], kCGImagePropertyExifFocalLength: 23],
        ]
        if gps {
            properties[kCGImagePropertyGPSDictionary] = [
                kCGImagePropertyGPSLatitude: 48.85837, kCGImagePropertyGPSLatitudeRef: "N",
                kCGImagePropertyGPSLongitude: 2.29448, kCGImagePropertyGPSLongitudeRef: "E",
            ]
        }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        try FileManager.default.removeItem(at: png)
        let first = fixture.items[0]
        fixture.items[0] = PhotoItem(id: url.lastPathComponent, primaryURL: url, pairedURL: nil,
            captureDate: first.captureDate, cameraModel: first.cameraModel, lensModel: first.lensModel,
            aperture: 5.6, shutterSpeed: 1.0 / 250, iso: 200, fileSize: first.fileSize, rating: first.rating,
            starRating: first.primaryFile.starRating, colorLabel: first.primaryFile.colorLabel)
    }
}

/// Focus peaking (1.15): a sharp subject over a soft background.
extension CaptureScenariosTests {
    private static func colorPatchSession(_ fixture: Fixture, actualSize: Bool) throws -> Surface {
        let image = try XCTUnwrap(FocusPeakingFixture.colorChart(patchWidth: 420, patchHeight: 220))
        let url = fixture.media.appendingPathComponent("PEAKING_COLORS.png")
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let first = fixture.items[0]
        let size = try XCTUnwrap(url.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        fixture.items.insert(PhotoItem(id: url.lastPathComponent, primaryURL: url, pairedURL: nil,
            captureDate: first.captureDate?.addingTimeInterval(-60), cameraModel: first.cameraModel, lensModel: first.lensModel,
            aperture: 2, shutterSpeed: 1.0 / 500, iso: 400, fileSize: Int64(size), rating: .undecided), at: 0)
        fixture.ready(mode: .gallery)
        fixture.store.setIndex(0)
        fixture.store.showFocusPeaking = true
        if actualSize { fixture.store.zoomToActual(at: NormalizedImagePosition(x: 0.5, y: 0.5)) }
        return Surface(view: AnyView(SessionView(store: fixture.store)), size: CGSize(width: 1280, height: 800), requiresToolbar: true)
    }

    private static func overlaySession(_ fixture: Fixture, bright: Bool, clipping: Bool, peaking: Bool,
                                       width: Int = 1800, format: UTType = .jpeg) throws -> Surface {
        let height = width * 2 / 3
        let sharp = try XCTUnwrap(FocusPeakingFixture.detail(width: width, height: height, noise: 0.01, bright: bright))
        let soft = try XCTUnwrap(FocusPeakingFixture.blurred(sharp, sigma: 5, noise: 0.01))
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        context.draw(soft, in: bounds)
        // The in-focus subject: an oval through the middle of the frame.
        context.addEllipse(in: bounds.insetBy(dx: CGFloat(width) * 0.22, dy: CGFloat(height) * 0.14))
        context.clip()
        context.draw(sharp, in: bounds)
        let image = try XCTUnwrap(context.makeImage())
        let url = fixture.media.appendingPathComponent("PEAKING_0001").appendingPathExtension(format == .jpeg ? "jpg" : "tiff")
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, format.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let first = fixture.items[0]
        let size = try XCTUnwrap(url.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        fixture.items.insert(PhotoItem(id: url.lastPathComponent, primaryURL: url, pairedURL: nil,
            captureDate: first.captureDate?.addingTimeInterval(-60), cameraModel: first.cameraModel, lensModel: first.lensModel,
            aperture: 2, shutterSpeed: 1.0 / 500, iso: 400, fileSize: Int64(size), rating: .undecided), at: 0)
        fixture.ready(mode: .gallery)
        fixture.store.setIndex(0)
        fixture.store.showClippingWarnings = clipping
        fixture.store.showFocusPeaking = peaking
        return Surface(view: AnyView(SessionView(store: fixture.store)), size: CGSize(width: 1280, height: 800), requiresToolbar: true)
    }
}

/// Scroller date label (1.15): eight months of dated photos, grouped by day.
extension CaptureScenariosTests {
    /// A held Open With plan above the limit; the fake workspace opens nothing.
    private static func openWithConfirmation(_ fixture: Fixture, defaultApp: Bool) throws -> Surface {
        fixture.ready(mode: .grid)
        let editor = PhotoEditorApplication(kind: .photoshop,
            url: URL(fileURLWithPath: "/Applications/Adobe Photoshop 2026/Adobe Photoshop 2026.app"),
            bundleIdentifier: "com.adobe.Photoshop", title: "Adobe Photoshop 2026")
        let urls = (0..<312).map { fixture.media.appendingPathComponent(String(format: "IMG_%04d.CR3", $0)) }
        let targets = OriginalFileTargets(files: urls.enumerated().map {
            OriginalFileTarget(fileID: $0.element.lastPathComponent, url: $0.element, itemIndex: $0.offset)
        }, leaderFileIndex: 0)
        fixture.store.pendingOpenWith = PendingOpenWith(targets: targets,
            plan: OpenWithPlan(requests: [.init(applicationURL: editor.url, urls: urls)]),
            choice: defaultApp ? .defaultApplication : .editor(editor),
            workspace: FakeOpenWithWorkspace(), readToken: nil, session: fixture.store.originalHandoffSession)
        return Surface(view: AnyView(SessionView(store: fixture.store)), size: CGSize(width: 1280, height: 800), requiresToolbar: true)
    }

    private static func datedGrid(_ fixture: Fixture, undatedTail: Int = 0) throws -> Surface {
        let template = fixture.items[0].primaryURL
        let calendar = Calendar.current
        fixture.items = try (0..<160).map { index in
            let name = String(format: "TRIP_%03d.png", index)
            let url = fixture.media.appendingPathComponent(name)
            try FileManager.default.copyItem(at: template, to: url)
            let date = calendar.date(from: DateComponents(year: 2025, month: 3 + index / 20,
                                                          day: 2 + (index % 20) / 4 * 5, hour: 9, minute: index % 4))
            return PhotoItem(id: name, primaryURL: url, pairedURL: nil, captureDate: index < 160 - undatedTail ? date : nil,
                             cameraModel: nil, lensModel: nil, fileSize: 1)
        }
        fixture.ready(mode: .grid)
        fixture.store.isGroupingEnabled = true
        fixture.store.sort = PhotoSort(key: .captureDate, ascending: true)
        fixture.store.setIndex(0)
        return Surface(view: AnyView(SessionView(store: fixture.store)),
                       size: CGSize(width: 1280, height: 800), requiresToolbar: true)
    }

    /// Native scroll to a fixed offset; the seam then presents the label as
    /// a drag would, using the real knob, formatter and first visible item.
    private static func scrollGrid(in controller: NSViewController, showsKnobLabel: Bool, fraction: CGFloat) throws {
        let scroll = try XCTUnwrap(OffscreenCapture.descendants(of: controller.view)
            .compactMap { $0 as? ReviewCollectionScrollView }.first { $0.knobLabel != nil })
        let clip = scroll.contentView
        let range = (scroll.documentView?.frame.height ?? 0) - clip.bounds.height
        clip.scroll(to: NSPoint(x: 0, y: (range * fraction).rounded()))
        scroll.reflectScrolledClipView(clip)
        scroll.layoutSubtreeIfNeeded()
        if showsKnobLabel { scroll.knobLabel?.presentForCapture() }
    }
}

/// What Photos knows of each item before a file loads.
private struct CapturePhotosInventory: PhotosReviewInventory {
    let count = 24
    func reviewAsset(at index: Int) -> PhotosReviewAsset {
        let isVideo = index % 6 == 5
        return PhotosReviewAsset(id: "asset-\(index)", filename: "\(isVideo ? "Video" : "Photo") \(index + 1)",
            captureDate: Date(timeIntervalSince1970: 1_792_440_000 - Double(index) * 7_200),
            mediaKind: isVideo ? .video : .photo, duration: isVideo ? 12 : nil,
            location: index % 2 == 0 ? PhotoGPSCoordinate(latitude: 55.6761, latitudeRef: nil, longitude: 12.5683, longitudeRef: nil) : nil)
    }
}
