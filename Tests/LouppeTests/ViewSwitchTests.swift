import AppKit
import SwiftUI
import XCTest
@testable import Louppe

@MainActor
final class ViewSwitchTests: XCTestCase {
    func testRepeatedGalleryGridSwitchesRenderTailMediaAndStayInteractive() async throws {
        _ = NSApplication.shared
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "louppe-view-switch-\(UUID().uuidString)",
                isDirectory: true
            )
        try FileManager.default.createDirectory(
            at: folder,
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: folder) }
        let fixture = repositoryRoot.appendingPathComponent(
            "Packaging/AppIcon/AppIcon.iconset/icon_128x128.png"
        )
        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)
        var items: [PhotoItem] = []
        items.reserveCapacity(106)
        for index in 0..<106 {
            let name = String(format: "ITEM_%03d.PNG", index)
            let url = folder.appendingPathComponent(name)
            try FileManager.default.copyItem(at: fixture, to: url)
            let values = try url.resourceValues(
                forKeys: [.contentModificationDateKey, .fileSizeKey]
            )
            items.append(PhotoItem(
                id: name,
                primaryURL: url,
                pairedURL: nil,
                captureDate: baseDate.addingTimeInterval(
                    Double(index / 12) * 24 * 60 * 60
                ),
                cameraModel: nil,
                lensModel: nil,
                primaryModificationDate: values.contentModificationDate,
                fileSize: Int64(values.fileSize ?? 0)
            ))
        }

        let defaultsName = "ViewSwitchTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: defaultsName))
        defer { defaults.removePersistentDomain(forName: defaultsName) }
        let store = SessionStore(reviewDefaults: defaults)
        store.items = items
        // Force the normal derived-index path, then exercise several real day
        // sections rather than one synthetic, ungrouped list.
        store.sort = PhotoSort(key: .name, ascending: true)
        store.sort = PhotoSort(key: .captureDate, ascending: true)
        store.phase = .ready

        let tail = try XCTUnwrap(items.last)
        let session = SessionView(store: store).defaultAppStorage(defaults)
#if LOUPPE_TEST_SEAMS
        var histogramStarts: [InfoHistogramTask: Int] = [:]
        let observedSession = session.environment(\.infoHistogramTaskStarted, { revision, task in
            if revision == tail.contentRevision { histogramStarts[task, default: 0] += 1 }
        })
#else
        let observedSession = session
#endif
        let hostingView = NSHostingView(rootView: observedSession.frame(width: 1_100, height: 720))
        hostingView.frame = NSRect(x: 0, y: 0, width: 1_100, height: 720)
        let window = NSWindow(
            contentRect: hostingView.frame,
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = hostingView
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        window.orderBack(nil)
        defer { window.contentView = nil; window.close() }
        try await waitForRenderedMode(
            .gallery,
            in: hostingView
        )

        // Change the current photo and the mode in one turn. Gallery's decode
        // debounce should cancel, while Grid must resolve and render the distant
        // lazy target before its thumbnail can enter the memory cache.
        store.currentIndex = items.count - 1
        let clock = ContinuousClock()
        let renderStart = clock.now
        store.viewMode = .grid
        try await waitForRenderedMode(.grid, in: hostingView)
        let renderElapsed = renderStart.duration(to: clock.now)
        XCTAssertLessThan(
            renderElapsed,
            .seconds(1),
            "the default Browser and Info panel must not block the first Grid frame"
        )

        // Media completion is deliberately measured separately: a slow RAW
        // decode may leave a placeholder briefly, but it must never delay the
        // Grid itself or prevent the main actor from rendering it.
        let thumbnailStart = clock.now
        try await waitForThumbnail(tail, in: hostingView)
        let thumbnailElapsed = thumbnailStart.duration(to: clock.now)
        XCTAssertLessThan(
            thumbnailElapsed,
            .seconds(2),
            "the tiny real-media fixture should still finish its thumbnail promptly"
        )
#if LOUPPE_TEST_SEAMS
        // A realized tile retains its pixels independently of NSCache. Exercise
        // the eviction that unrelated suite/media work can cause after decode.
        ImagePipeline.shared.evictThumbnailForTesting(for: tail)
        XCTAssertNil(ImagePipeline.shared.cachedThumbnail(for: tail))
        try await waitForThumbnail(tail, in: hostingView)
        // Restore the warm-cache setup before measuring warm view switches.
        let warmThumbnail = await ImagePipeline.shared.thumbnail(for: tail)
        XCTAssertNotNil(warmThumbnail)
#endif
        hostingView.layoutSubtreeIfNeeded()
        let allClickSurfaceSizes = descendants(of: hostingView)
            .compactMap { ($0 as? GridImmediateClickSurface.ClickView)?.frame.size }
        let photoClickSurfaces = allClickSurfaceSizes.filter {
            $0.height >= store.gridThumbSize - 1
        }
        XCTAssertTrue(
            photoClickSurfaces.contains {
                $0.width >= store.gridThumbSize - 1
            },
            "Grid media surfaces must fill the adaptive column instead of shrinking to the thumbnail image's intrinsic size; rendered sizes: \(allClickSurfaceSizes)"
        )


#if LOUPPE_TEST_SEAMS
        try await waitForMetadataRead(of: tail)
        let metadataCallCount = MetadataExtractorTestProbe.shared.callCount(
            for: tail.contentRevision
        )
        XCTAssertEqual(histogramStarts, [.preview: 1, .raw: 1])
#endif
        let sharedMetadataMarker = try XCTUnwrap(
            renderMarker(.metadata, in: hostingView)
        )

        store.viewMode = .gallery
        try await waitForRenderedMode(.gallery, in: hostingView)
        XCTAssertTrue(
            renderMarker(.metadata, in: hostingView)
                === sharedMetadataMarker
        )
        let warmStart = clock.now
        for _ in 0..<5 {
            store.viewMode = .grid
            try await waitForRenderedMode(.grid, in: hostingView)
            XCTAssertTrue(
                renderMarker(.metadata, in: hostingView)
                    === sharedMetadataMarker
            )
            store.viewMode = .gallery
            try await waitForRenderedMode(.gallery, in: hostingView)
            XCTAssertTrue(
                renderMarker(.metadata, in: hostingView)
                    === sharedMetadataMarker
            )
        }
        let warmElapsed = warmStart.duration(to: clock.now)

        XCTAssertLessThan(
            warmElapsed,
            CITimingBudget.scaled(.milliseconds(1_500), onCI: 4),
            "warm view switches should never wait on media I/O or rebuild every control geometry"
        )
        XCTAssertEqual(store.viewMode, .gallery)

#if LOUPPE_TEST_SEAMS
        // Check the task entries as well as actual reads. A cache hit can
        // hide a restarted RAW task if only source reads are counted.
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(histogramStarts, [.preview: 1, .raw: 1],
                       "Gallery/Grid switches must preserve both histogram tasks")
        XCTAssertEqual(
            MetadataExtractorTestProbe.shared.callCount(
                for: tail.contentRevision
            ),
            metadataCallCount,
            "Gallery/Grid switches must keep one metadata task alive"
        )
#endif

        // Let best-effort thumbnail writes finish before deleting the fixture
        // files and their unique disk-cache entries.
        await ImagePipeline.shared.waitForPendingDiskWrites()
        removeDiskCacheEntries(for: items)
    }

    private func waitForRenderedMode(
        _ mode: ViewMode,
        in hostingView: NSView
    ) async throws {
        let expected: SessionRenderMarker.Kind
        let unexpected: SessionRenderMarker.Kind
        switch mode {
        case .gallery:
            expected = .gallery
            unexpected = .grid
        case .grid:
            expected = .grid
            unexpected = .gallery
        case .map:
            return XCTFail("The map has no render marker")
        }
        for _ in 0..<200 {
            hostingView.layoutSubtreeIfNeeded()
            if renderMarker(expected, in: hostingView) != nil,
               renderMarker(unexpected, in: hostingView) == nil {
                return
            }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("\(mode) did not finish rendering")
        throw NSError(domain: "ViewSwitchTests", code: 1)
    }

    private func waitForThumbnail(
        _ item: PhotoItem,
        in hostingView: NSView
    ) async throws {
        for _ in 0..<400 {
            hostingView.layoutSubtreeIfNeeded()
#if LOUPPE_TEST_SEAMS
            // Cache membership is neither a render receipt nor guaranteed after
            // delivery. Require pixels in the actual visible, distant Grid cell.
            if let grid = descendants(of: hostingView).compactMap({ $0 as? ReviewCollectionScrollView })
                .first(where: { descendants(of: $0).contains { $0 is GridImmediateClickSurface.ClickView } }),
               descendants(of: grid).compactMap({ $0 as? ThumbnailRenderMarker.MarkerView })
                .contains(where: {
                    $0.revision == item.contentRevision && $0.hasImage
                        && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty
                }) {
                return
            }
#endif
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("the distant current Grid tile never displayed its thumbnail")
        throw NSError(domain: "ViewSwitchTests", code: 2)
    }

    private func renderMarker(
        _ kind: SessionRenderMarker.Kind,
        in view: NSView
    ) -> SessionRenderMarker.MarkerView? {
        if let marker = view as? SessionRenderMarker.MarkerView,
           marker.kind == kind {
            return marker
        }
        for subview in view.subviews {
            if let marker = renderMarker(kind, in: subview) {
                return marker
            }
        }
        return nil
    }

    private func descendants(of view: NSView) -> [NSView] {
        view.subviews.flatMap { [$0] + descendants(of: $0) }
    }

#if LOUPPE_TEST_SEAMS
    private func waitForMetadataRead(of item: PhotoItem) async throws {
        for _ in 0..<200 {
            if MetadataExtractorTestProbe.shared.callCount(
                for: item.contentRevision
            ) > 0 {
                return
            }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("the shared Info panel never read the current item's metadata")
        throw NSError(domain: "ViewSwitchTests", code: 3)
    }
#endif

    /// Test hosts use a disposable per-process thumbnail root. Remove the
    /// current key and its v5 promotion source so the next load is cold.
    private func removeDiskCacheEntries(for items: [PhotoItem]) {
        let root = ImagePipeline.shared.diskCacheRootForTesting
        for item in items {
            for key in [
                ImagePipeline.cacheKey(for: item),
                ImagePipeline.v5ThumbnailCacheKey(for: item),
            ] {
                try? FileManager.default.removeItem(
                    at: root.appendingPathComponent(
                        ImagePipeline.diskFileName(for: key)
                    )
                )
            }
        }
    }

    private var repositoryRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }
}
