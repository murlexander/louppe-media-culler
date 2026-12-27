import AppKit
import SwiftUI
import XCTest
@testable import Louppe

@MainActor
final class ReviewControlsConsistencyTests: XCTestCase {
    func testArchiveAndVideoControlFrames() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        store.archiveFolderIndex = ArchiveFolderIndex(root: fixture.root, directories: [
            .init(id: "Year", parentID: "", name: "Year"),
            .init(id: "Year/Shoot", parentID: "Year", name: "Shoot")
        ], items: [])
        let headerSize = CGSize(width: ArchiveFolderPaneWidth.range.lowerBound, height: 72)
        let header = NSHostingView(rootView: VStack(spacing: 0) {
            ArchiveNavigationHeader {
                HStack(spacing: 6) {
                    ArchivePaneSwitcher(store: store)
                    Spacer(minLength: 0)
                    ArchiveExpandAllButton(store: store)
                }
            }
            Divider()
            Spacer()
        }.frame(width: headerSize.width, height: headerSize.height)
            .environment(\.accessibilityEnabled, true))
        let headerWindow = SelectionInteractionFixture.mount(header, size: headerSize)
        defer { headerWindow.close() }
        try await SelectionInteractionFixture.settle(header)
        let expand = try frame("Expand All", in: header, window: headerWindow)
        assertFullSize(expand)
        for point in edgePoints(expand) {
            try SelectionInteractionFixture.click(point, window: headerWindow)
            XCTAssertTrue(store.archiveExpandedFolderIDs.contains("Year"))
            try await SelectionInteractionFixture.settle(header)
            let collapse = try frame("Collapse All", in: header, window: headerWindow)
            XCTAssertEqual(collapse, expand, "The two glyphs should use the same target")
            try SelectionInteractionFixture.click(point, window: headerWindow)
            XCTAssertFalse(store.archiveExpandedFolderIDs.contains("Year"))
            try await SelectionInteractionFixture.settle(header)
        }

        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/AccessibilityMedia/captioned-described.mov")
        let item = PhotoItem(id: source.path, primaryURL: source, pairedURL: nil, captureDate: nil,
                             cameraModel: nil, lensModel: nil, mediaKind: .video,
                             duration: 8, videoIsPlayable: true, fileSize: 0)
        let playback = VideoPlaybackController()
        let videoSize = CGSize(width: 640, height: 360)
        let video = NSHostingView(rootView: GalleryVideoPlayerView(item: item, playback: playback)
            .frame(width: videoSize.width, height: videoSize.height)
            .environment(\.accessibilityEnabled, true))
        let videoWindow = SelectionInteractionFixture.mount(video, size: videoSize)
        defer { playback.stop(); videoWindow.close() }
        try await SelectionInteractionFixture.settle(video)
        let fullScreen = try frame("Toggle full screen", in: video, window: videoWindow)
        let pictureInPicture = try frame("Picture in Picture", in: video, window: videoWindow)
        if #available(macOS 26.0, *) {
            // One 80 × 36 capsule: two adjacent 36-point targets inside 4-point
            // side padding, 12 points from the top and trailing edges.
            for target in [fullScreen, pictureInPicture] {
                XCTAssertEqual(target.width, 36, accuracy: 0.5, "\(target)")
                XCTAssertEqual(target.height, 36, accuracy: 0.5, "\(target)")
            }
            XCTAssertEqual(fullScreen.minX, pictureInPicture.maxX, accuracy: 0.5)
            XCTAssertEqual(videoSize.width - fullScreen.maxX, 16, accuracy: 0.5)
            XCTAssertEqual(videoSize.height - fullScreen.maxY, 12, accuracy: 0.5)
            XCTAssertEqual(pictureInPicture.midY, fullScreen.midY, accuracy: 0.5)
        } else {
            XCTAssertFalse(fullScreen.intersects(pictureInPicture))
            XCTAssertEqual(fullScreen.midX - pictureInPicture.midX, 40, accuracy: 0.5)
            XCTAssertEqual(videoSize.width - fullScreen.midX, 26, accuracy: 0.5)
        }
        print("Review control targets: expand \(expand.size), full screen \(fullScreen.size), PiP \(pictureInPicture.size)")
    }

    func testVideoCornerControlsKeepTwoSeparateFullTargets() async throws {
        let size = CGSize(width: 200, height: 80)
        for direction in [LayoutDirection.leftToRight, .rightToLeft] {
            for supported in [true, false] {
                var pictureInPictureClicks = 0
                var fullScreenClicks = 0
                let host = NSHostingView(rootView: GalleryVideoCornerControls(
                    isPictureInPictureActive: false, pictureInPictureSupported: supported,
                    togglePictureInPicture: { pictureInPictureClicks += 1 },
                    toggleFullScreen: { fullScreenClicks += 1 }
                )
                    .frame(width: size.width, height: size.height)
                    .environment(\.layoutDirection, direction)
                    .environment(\.accessibilityEnabled, true))
                let window = SelectionInteractionFixture.mount(host, size: size)
                defer { window.close() }
                try await SelectionInteractionFixture.settle(host)
                let pictureInPicture = try frame("Picture in Picture", in: host, window: window)
                let fullScreen = try frame("Toggle full screen", in: host, window: window)
                assertFullSize(pictureInPicture)
                assertFullSize(fullScreen)
                XCTAssertFalse(pictureInPicture.insetBy(dx: 0.5, dy: 0.5).intersects(fullScreen))
                // Full Screen stays at the trailing end in either direction.
                if direction == .leftToRight {
                    XCTAssertLessThan(pictureInPicture.midX, fullScreen.midX)
                } else {
                    XCTAssertGreaterThan(pictureInPicture.midX, fullScreen.midX)
                }
                for point in edgePoints(fullScreen) + [seamPoint(in: fullScreen, beside: pictureInPicture)] {
                    let before = fullScreenClicks
                    try SelectionInteractionFixture.click(point, window: window)
                    try await SelectionInteractionFixture.settle(host)
                    XCTAssertEqual(fullScreenClicks, before + 1, "Click at \(point) in \(fullScreen) (\(direction))")
                }
                for point in edgePoints(pictureInPicture) + [seamPoint(in: pictureInPicture, beside: fullScreen)] {
                    let before = pictureInPictureClicks
                    try SelectionInteractionFixture.click(point, window: window)
                    try await SelectionInteractionFixture.settle(host)
                    XCTAssertEqual(pictureInPictureClicks, before + (supported ? 1 : 0),
                                   "Click at \(point) in \(pictureInPicture) (\(direction), supported \(supported))")
                }
                XCTAssertEqual(fullScreenClicks, 6, "Picture in Picture clicks never reach Full Screen")
            }
        }
    }

    func testOlderSystemsVideoCornerButtonTakesClicksAcrossItsWholeTarget() async throws {
        var clicks = 0
        let size = CGSize(width: 120, height: 80)
        let host = NSHostingView(rootView: GalleryVideoCornerButton(
            systemName: "arrow.up.left.and.arrow.down.right", help: "Toggle full screen", style: .bordered
        ) { clicks += 1 }
            .frame(width: size.width, height: size.height)
            .environment(\.accessibilityEnabled, true))
        let window = SelectionInteractionFixture.mount(host, size: size)
        defer { window.close() }
        try await SelectionInteractionFixture.settle(host)
        let target = try frame("Toggle full screen", in: host, window: window)
        assertFullSize(target)
        for point in edgePoints(target) {
            let before = clicks
            try SelectionInteractionFixture.click(point, window: window)
            try await SelectionInteractionFixture.settle(host)
            XCTAssertEqual(clicks, before + 1, "Click at \(point) in \(target)")
        }
    }

    func testOpeningGridAndBrowserDeliverSelectionAndScrollEvents() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let items = try fixture.readyStore(count: 36).items
        let size = CGSize(width: 850, height: 620)
        for mode in [ViewMode.grid, .gallery] {
            let surface: OpeningViewportSurface = mode == .grid ? .grid : .browser
            let state = OpeningSessionState(snapshot: .init(items: items), viewMode: mode, sourceAccess: nil)
            let host = NSHostingView(rootView: OpeningSessionContent(state: state, showsBrowser: true,
                gridThumbnailSize: 160).frame(width: size.width, height: size.height)
                .environment(\.accessibilityEnabled, true))
            let window = SelectionInteractionFixture.mount(host, size: size)
            defer { window.close() }
            try await SelectionInteractionFixture.settle(host)
            let scroll = try XCTUnwrap(SelectionInteractionFixture.descendants(host)
                .compactMap { $0 as? ReviewCollectionScrollView }.first)
            let item = try frame(items[1].displayName, in: scroll, window: window)
            // Grid captions and media both belong to the same opening target.
            let point = CGPoint(x: item.midX, y: mode == .grid ? item.minY + 8 : item.midY)
            let tile = try XCTUnwrap(host.hitTest(host.superview?.convert(point, from: nil) ?? point)
                as? GridImmediateClickSurface.ClickView)
            XCTAssertNil(tile.dragPlan)
            if #available(macOS 27.0, *) {
                let recognizers = tile.gestureRecognizers.compactMap { $0 as? NSClickGestureRecognizer }
                XCTAssertEqual(recognizers.count, 2)
                XCTAssertTrue(recognizers.allSatisfy { $0.isCancellableByScrollGesture && $0.allowedTouchTypes == .direct })
            }
            try clickTile(point, window: window)
            XCTAssertEqual(state.currentIndex, 1, "The first mouse-up selects immediately in \(mode)")
            XCTAssertEqual(state.viewMode, mode)

            let rangeEnd = try frame(items[3].displayName, in: scroll, window: window)
            let rangePoint = CGPoint(x: rangeEnd.midX, y: rangeEnd.midY)
            try clickTile(rangePoint, window: window, modifiers: .shift)
            XCTAssertEqual(state.currentIndex, 1)
            XCTAssertEqual(state.selectedIDs, Set(items[1...3].map(\.id)))
            try clickTile(rangePoint, window: window, modifiers: .command)
            XCTAssertEqual(state.selectedIDs, Set(items[1...2].map(\.id)))
            XCTAssertEqual(state.handoff().selectedPhysicalFileIDs, Set(items[1...2].map { $0.primaryFile.id }))

            let before = scroll.contentView.bounds.minY
            try scrollOverTile(at: point, window: window)
            try await SelectionInteractionFixture.settle(host)
            XCTAssertGreaterThan(scroll.contentView.bounds.minY, before + 100)
            XCTAssertEqual(scroll.contentView.bounds.minX, 0)
            XCTAssertEqual(state.currentIndex, 1)
            XCTAssertEqual(state.selectedIDs, Set(items[1...2].map(\.id)))
            XCTAssertNotNil(state.handoff().viewportReceipts[surface])

            scroll.contentView.scroll(to: .zero)
            scroll.reflectScrolledClipView(scroll.contentView)
            try await SelectionInteractionFixture.settle(host)
            try clickTile(point, window: window)
            XCTAssertEqual(state.viewMode, mode, "Gallery opens only on the second Grid click")
            try clickTile(point, window: window, clickCount: 2)
            XCTAssertEqual(state.viewMode, .gallery)
            XCTAssertEqual(state.handoff().currentPhysicalFileID, items[1].primaryFile.id)
            XCTAssertTrue(state.selectedIDs.isEmpty)
        }
    }

    func testHistogramToggleReceivesClicksAcrossItsTargetBesideTheChart() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 1)
        store.viewMode = .gallery
        store.showClippingWarnings = false
        let item = try XCTUnwrap(store.currentItem)
        let analysis = HistogramAnalysis(bins: [1], sampleCount: 1, shadowCount: 0, highlightCount: 0)
        // Padded as in Info: the target reaches 8 points past the section's
        // trailing edge, into that padding.
        let size = CGSize(width: 274, height: 184)
        let host = NSHostingView(rootView: HistogramSection(item: item, analysis: analysis,
            source: .renderedPreview, loadFailed: false, store: store).padding(12)
            .frame(width: size.width, height: size.height)
            .environment(\.accessibilityEnabled, true))
        let window = SelectionInteractionFixture.mount(host, size: size)
        defer { window.close() }
        try await SelectionInteractionFixture.settle(host)
        let target = try frame("Clipping Overlay", in: host, window: window)
        assertFullSize(target)
        XCTAssertTrue(host.convert(host.bounds, to: nil).contains(target), "\(target)")
        let chart = try frame("Luminance histogram", in: host, window: window)
        // The 16-point header keeps full targets by letting them reach about
        // 4 points over the chart's top; those points belong to the toggle
        // (the edge clicks below), the chart under the target stays inert.
        XCTAssertLessThanOrEqual(target.intersection(chart).height, 4.5, "\(target) over \(chart)")
        let chartPoint = CGPoint(x: target.midX, y: chart.midY)
        try SelectionInteractionFixture.click(chartPoint, window: window)
        XCTAssertFalse(store.showClippingWarnings)
        for point in edgePoints(target) {
            try SelectionInteractionFixture.click(point, window: window)
            XCTAssertTrue(store.showClippingWarnings, "Click at \(point) in \(target)")
            try await SelectionInteractionFixture.settle(host)
            try SelectionInteractionFixture.click(point, window: window)
            XCTAssertFalse(store.showClippingWarnings)
            try await SelectionInteractionFixture.settle(host)
        }
    }

    func testPhotosOriginalFailureKeepsReviewImageAndBothRemedies() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        let provider = FailingOriginalProvider()
        let session = PhotosMediaSession(provider: provider, folder: fixture.root)
        let reference = PhotosMediaReference(assetID: "preview", session: session)
        let item = PhotoItem(primaryFile: PhotoFile(id: reference.assetID,
            url: fixture.root.appendingPathComponent("Review.jpg"), captureDate: nil,
            cameraModel: nil, lensModel: nil, fileSize: 0, photosMedia: reference))
        let size = CGSize(width: 370, height: 410)
        for appearance in OffscreenCapture.Appearance.allCases {
            store.zoomToFit()
            let host = NSHostingView(rootView: PhotosGalleryView(store: store, item: item, reference: reference)
                .environment(\.accessibilityEnabled, true)
                .frame(width: size.width, height: size.height)
                .background(Color.appBackground)
                .tint(Color.louppeAccent)
                .environment(\.colorScheme, appearance.scheme))
            let window = SelectionInteractionFixture.mount(host, size: size)
            window.appearance = appearance.native
            defer { window.close() }
            try await SelectionInteractionFixture.settle(host)
            _ = try frame(item.displayName, in: host, window: window)
            let initialRequests = await provider.requests
            try SelectionInteractionFixture.clickControl("Open Original Detail", in: host, window: window)
            try await SelectionInteractionFixture.settle(host)
            let preview = try frame(item.displayName, in: host, window: window)
            let retry = try frame("Retry Original", in: host, window: window)
            let settings = try frame("Open Settings…", in: host, window: window)
            XCTAssertFalse(preview.intersects(retry))
            XCTAssertFalse(preview.intersects(settings))
            XCTAssertFalse(retry.intersects(settings))
            XCTAssertTrue(host.convert(host.bounds, to: nil).contains(retry.union(settings)))
            // Under the photo the remedies keep their natural width and share
            // one trailing row when they fit.
            XCTAssertLessThan(retry.width, size.width / 2, "\(retry)")
            XCTAssertLessThan(settings.width, size.width / 2, "\(settings)")
            XCTAssertEqual(retry.midY, settings.midY, accuracy: 1, "\(retry) \(settings)")
            XCTAssertLessThan(retry.maxX, settings.minX)
            try fixture.capture(host, name: "photos-original-error-\(appearance.rawValue)")
            try SelectionInteractionFixture.clickControl("Retry Original", in: host, window: window)
            try await SelectionInteractionFixture.settle(host)
            _ = try frame(item.displayName, in: host, window: window)
            let requests = await provider.requests
            XCTAssertEqual(requests, initialRequests + 2)
        }
    }

    func testInfoMediaSectionsUseTheCaptionHeadingOfStarsAndColorLabel() throws {
        let views = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/Louppe/Views")
        for file in ["MetadataPanel.swift", "AudioLevelView.swift", "MediaTrackSelectionControls.swift"] {
            let source = try String(contentsOf: views.appendingPathComponent(file), encoding: .utf8)
            XCTAssertFalse(source.contains(".subheadline.weight(.semibold)"),
                           "\(file): Info section headings are caption-sized secondary labels")
        }
    }

    func testInlineBannerStacksActionsAtOneSharedWidthWhenTheyDoNotFit() async throws {
        let width: CGFloat = 220
        let host = NSHostingView(rootView: StatusBanner(systemImage: "icloud.slash", emphasis: .warning,
                                                        placement: .inline) {
            Text(verbatim: "This original needs iCloud access.")
        } actions: {
            Button("Retry Original") {}
            Button("Open Settings…") {}
        }
        .frame(width: width)
        .environment(\.accessibilityEnabled, true))
        let window = SelectionInteractionFixture.mount(host, size: CGSize(width: width, height: 200))
        defer { window.close() }
        try await SelectionInteractionFixture.settle(host)
        let retry = try frame("Retry Original", in: host, window: window)
        let settings = try frame("Open Settings…", in: host, window: window)
        // Window coordinates grow upward: Open Settings… sits below Retry Original.
        XCTAssertGreaterThan(retry.minY, settings.maxY - 1, "Stacked: \(retry) \(settings)")
        XCTAssertEqual(retry.maxX, settings.maxX, accuracy: 1, "Trailing edges align")
        if #available(macOS 26.0, *) {
            XCTAssertEqual(retry.width, settings.width, accuracy: 1, "One shared width")
        }
        XCTAssertLessThan(max(retry.width, settings.width), width - 28 - 20, "Not the full pane")
    }

    /// Info's container takes the whole window, so a notice once lay over the
    /// Browser's header and the filename in Info.
    func testANoticeAboveTheSessionCoversNothing() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 6)
        store.announce = { _ in }
        store.viewMode = .gallery
        store.showMetadataPanel = true
        let window = PinnedOffscreenWindow(contentRect: CGRect(x: -20_000, y: -20_000, width: 1200, height: 760),
                                           styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(rootView: RootView(store: store))
        window.orderBack(nil)
        defer { window.contentViewController = nil; window.close() }
        let host = try XCTUnwrap(window.contentViewController?.view)
        func tops() async throws -> [CGFloat] {
            try await SelectionInteractionFixture.settle(host)
            return SelectionInteractionFixture.descendants(host).compactMap { $0 as? NSScrollView }
                .filter { $0.bounds.width > 100 && $0.bounds.height > 200 }
                .map { $0.convert($0.bounds, to: nil).maxY }
        }
        let before = try await tops()
        XCTAssertGreaterThanOrEqual(before.count, 2, "Browser and Info")
        store.cameraNotice = "The camera is disconnected."
        let after = try await tops()
        XCTAssertEqual(after.count, before.count)
        for (before, after) in zip(before, after) { XCTAssertGreaterThan(before - after, 20) }
        store.cameraNotice = nil
        let again = try await tops()
        XCTAssertEqual(again, before)
    }

    /// Clean Up's panel locks the window: a click on a tile under the panel
    /// or beside it reaches nothing until the job ends.
    func testCleanUpProgressLocksTheReviewSurface() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let progress = CleanUpProgress(action: .movingToTrash, done: 3, total: 8)
        let size = CGSize(width: 900, height: 640)
        for appearance in OffscreenCapture.Appearance.allCases {
            let store = try fixture.readyStore(count: 24)
            store.announce = { _ in }
            store.progressPanelMountDelay = .zero
            store.presentCleanUpProgressForTesting(progress)
            let controller = NSHostingController(rootView: RootView(store: store)
                .environment(\.accessibilityEnabled, true)
                .environment(\.colorScheme, appearance.scheme))
            // RootView sizes a session window to the screen; this one stays off it.
            let window = PinnedOffscreenWindow(contentRect: CGRect(origin: CGPoint(x: -20_000, y: -20_000), size: size),
                                               styleMask: [.titled, .resizable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentViewController = controller
            window.appearance = appearance.native
            window.orderBack(nil)
            window.makeKey()
            defer { window.contentViewController = nil; window.close() }
            let host = controller.view
            try await SelectionInteractionFixture.settle(host)
            // The heading and the bar share the title; together they span the panel.
            let panel = SelectionInteractionFixture.elements(host)
                .filter { SelectionInteractionFixture.label($0) == progress.title }
                .compactMap { ($0.value(forKey: "accessibilityFrame") as? NSValue)?.rectValue }
                .map(window.convertFromScreen)
                .reduce(CGRect.null) { $0.union($1) }
            XCTAssertFalse(panel.isNull, "The panel shows")
            // Grid tiles' AppKit click surfaces: one under the panel, one beside it.
            func tileSurfaces() -> [CGRect] {
                SelectionInteractionFixture.descendants(host)
                    .compactMap { $0 as? GridImmediateClickSurface.ClickView }
                    .filter { $0.bounds.height > 100 }
                    .map { $0.convert($0.bounds, to: nil) }
                    .filter { host.convert(host.bounds, to: nil).contains($0) }
            }
            let surfaces = tileSurfaces()
            let under = try XCTUnwrap(surfaces.lazy.map { $0.intersection(panel) }.first { !$0.isEmpty })
            let beside = try XCTUnwrap(surfaces.last { !$0.intersects(panel) })
            for point in [CGPoint(x: under.midX, y: under.midY), CGPoint(x: beside.midX, y: beside.midY)] {
                try SelectionInteractionFixture.click(point, window: window)
            }
            try await SelectionInteractionFixture.settle(host)
            XCTAssertEqual(store.currentIndex, 0, "No click reached the locked grid")
            try fixture.capture(host, name: "cleanup-progress-\(appearance.rawValue)")

            store.presentCleanUpProgressForTesting(nil)
            try await SelectionInteractionFixture.settle(host)
            // The grid relays out when the job ends; click a tile as it is now.
            let tile = try XCTUnwrap(tileSurfaces().last)
            try SelectionInteractionFixture.click(CGPoint(x: tile.midX, y: tile.midY), window: window)
            try await SelectionInteractionFixture.settle(host)
            XCTAssertNotEqual(store.currentIndex, 0, "Clicks return after the job")
        }
    }

    func testUndecidedRingKeepsQuietInkAndSupportsOpaqueBackdrop() {
        let role = MediaBadgeBackdropRole.undecidedRing
        XCTAssertEqual(role.opacity(increasedContrast: false, reduceTransparency: false), 0.40)
        XCTAssertEqual(role.opacity(increasedContrast: true, reduceTransparency: false), 0.80)
        for increasedContrast in [false, true] {
            XCTAssertEqual(role.opacity(increasedContrast: increasedContrast, reduceTransparency: true), 1)
        }
    }

    private func clickTile(_ point: CGPoint, window: NSWindow, modifiers: NSEvent.ModifierFlags = [],
                           clickCount: Int = 1) throws {
        // Tile mouse-down returns immediately. Dispatch both events to the window
        // as in the Ready Grid test, without fetching mouse-up from the app queue.
        for (offset, type) in [NSEvent.EventType.leftMouseDown, .leftMouseUp].enumerated() {
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: modifiers,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: offset + 1, clickCount: clickCount,
                pressure: type == .leftMouseDown ? 1 : 0))
            window.sendEvent(event)
        }
    }

    private func scrollOverTile(at point: CGPoint, window: NSWindow) throws {
        let screen = window.convertPoint(toScreen: point)
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        for _ in 0..<3 {
            let wheel = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel,
                                              wheelCount: 2, wheel1: -120, wheel2: 30, wheel3: 0))
            wheel.location = CGPoint(x: screen.x, y: primaryHeight - screen.y)
            wheel.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(window.windowNumber))
            wheel.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent,
                                       value: Int64(window.windowNumber))
            // Use a precise wheel event in the inactive window. AppKit's
            // phase-based gesture tracking loop needs a visible window.
            let probe = try XCTUnwrap(NSEvent(cgEvent: wheel))
            wheel.location.x -= probe.locationInWindow.x - point.x
            wheel.location.y += probe.locationInWindow.y - point.y
            let event = try XCTUnwrap(NSEvent(cgEvent: wheel))
            XCTAssertEqual(event.locationInWindow.x, point.x, accuracy: 1)
            XCTAssertEqual(event.locationInWindow.y, point.y, accuracy: 1)
            window.sendEvent(event)
        }
    }

    /// One point inside `frame`, a point from its edge shared with `neighbor`.
    private func seamPoint(in frame: CGRect, beside neighbor: CGRect) -> CGPoint {
        CGPoint(x: frame.midX < neighbor.midX ? frame.maxX - 1 : frame.minX + 1, y: frame.midY)
    }

    private func edgePoints(_ frame: CGRect) -> [CGPoint] {
        [CGPoint(x: frame.midX, y: frame.midY),
         CGPoint(x: frame.minX + 3, y: frame.midY),
         CGPoint(x: frame.maxX - 3, y: frame.midY),
         CGPoint(x: frame.midX, y: frame.minY + 3),
         CGPoint(x: frame.midX, y: frame.maxY - 3)]
    }

    private func assertFullSize(_ frame: CGRect, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertGreaterThanOrEqual(frame.width, 36, "\(frame)", file: file, line: line)
        XCTAssertGreaterThanOrEqual(frame.height, 36, "\(frame)", file: file, line: line)
    }

    private func frame(_ label: String, in host: NSView, window: NSWindow) throws -> CGRect {
        let labels = SelectionInteractionFixture.elements(host).compactMap { element in
            SelectionInteractionFixture.label(element).map { ($0, element) }
        }
        let element = try XCTUnwrap(labels.first { $0.0 == label }?.1,
            "Missing mounted accessibility label \(label) among \(labels.map { $0.0 })")
        return window.convertFromScreen(try XCTUnwrap(element.value(forKey: "accessibilityFrame") as? NSValue).rectValue)
    }
}

private actor FailingOriginalProvider: PhotosMediaProvider {
    private(set) var requests = 0

    func image(assetID: String, pixels: Int, network: Bool,
               progress: @escaping @Sendable (Double) -> Void) -> PhotosReviewImage {
        let size = CGSize(width: 320, height: 180)
        let image = NSImage(size: size, flipped: false) { rect in
            NSColor.systemIndigo.setFill()
            rect.fill()
            return true
        }
        return PhotosReviewImage(image: image, pixels: size)
    }

    func original(assetID: String, destination: URL, maximumBytes: Int64, network: Bool,
                  progress: @escaping @Sendable (Double) -> Void) throws -> Int64 {
        requests += 1
        throw PhotosLibraryError.iCloudDownloadRequired
    }

    func preheat(assetIDs: [String]) {}
    func stop() {}
}
