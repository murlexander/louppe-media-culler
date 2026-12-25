import AppKit
import CoreImage
import ImageIO
import UniformTypeIdentifiers
import XCTest
import SwiftUI
@testable import Louppe

/// Fit sizing tiers, header-sized zoom readout and ordered, one-lane
/// neighbour prefetch. Workers are fault-injected; decodes use real files.
@MainActor
final class NextPhotoSpeedTests: XCTestCase {
    // MARK: Fit sizing

    func testExactScaleCoversDisplayWithinHardBound() {
        let laptop = CGSize(width: 3024, height: 1964)
        let fiveK = CGSize(width: 5120, height: 2880)
        let landscape = CGSize(width: 7728, height: 5152)
        // Half covers a laptop's fitted 2,946 pixels; a quarter (1,932) would not.
        XCTAssertEqual(ImagePipeline.exactScalePixelSize(orientedSize: landscape, coverage: laptop), 3864)
        // 5K needs 4,320; half misses it, so the bounded request stays.
        XCTAssertEqual(ImagePipeline.exactScalePixelSize(orientedSize: landscape, coverage: fiveK), ImagePipeline.fullPixelSize)
        // A portrait photo on 5K is height-limited (2,880): half covers.
        XCTAssertEqual(ImagePipeline.exactScalePixelSize(orientedSize: CGSize(width: 5152, height: 7728), coverage: fiveK), 3864)
        // Within the hard bound, native size avoids resampling.
        XCTAssertEqual(ImagePipeline.exactScalePixelSize(orientedSize: CGSize(width: 4500, height: 3000), coverage: laptop), 4500)
        XCTAssertEqual(ImagePipeline.exactScalePixelSize(orientedSize: CGSize(width: 4000, height: 3000), coverage: laptop), ImagePipeline.fullPixelSize)
        // A half-scale below the custom-zoom floor uses the bounded request.
        XCTAssertEqual(ImagePipeline.exactScalePixelSize(orientedSize: CGSize(width: 6001, height: 4001), coverage: laptop), ImagePipeline.fullPixelSize)
        // A small display must retain the same detail floor as the laptop.
        XCTAssertEqual(ImagePipeline.exactScalePixelSize(orientedSize: landscape, coverage: CGSize(width: 1920, height: 1080)), 3864)
        for size in [landscape, CGSize(width: 9000, height: 6000), CGSize(width: 20000, height: 400)] {
            for coverage in [laptop, fiveK, CGSize(width: 7680, height: 4320)] {
                XCTAssertLessThanOrEqual(ImagePipeline.exactScalePixelSize(orientedSize: size, coverage: coverage), ImagePipeline.fitOutputPixelBound)
            }
        }
    }

    func testSmallDisplaysKeepCustomZoomDetailFloorAndLaptopHalfScale() {
        for coverage in [CGSize(width: 1280, height: 800), CGSize(width: 1920, height: 1080), CGSize(width: 3024, height: 1964)] {
            for longEdge: CGFloat in [4000, 4800, 6001, 7728, 9000, 16000] {
                let result = ImagePipeline.exactScalePixelSize(
                    orientedSize: CGSize(width: longEdge, height: longEdge * 2 / 3), coverage: coverage)
                XCTAssertGreaterThanOrEqual(result, min(longEdge, 3840))
                XCTAssertLessThanOrEqual(result, ImagePipeline.fitOutputPixelBound)
            }
        }
        XCTAssertEqual(ImagePipeline.exactScalePixelSize(
            orientedSize: CGSize(width: 7728, height: 5152), coverage: CGSize(width: 3024, height: 1964)), 3864)
    }

    func testMountedPreviewReloadsDisplayTierAndRejectsRetiredCompletion() async throws {
        guard NSScreen.main != nil else { throw XCTSkip("A WindowServer screen is required") }
        let originalCoverage = ImagePipeline.displayCoverage
        defer { ImagePipeline.setDisplayCoverageForTesting(originalCoverage) }
        let laptop = CGSize(width: 3024, height: 1964)
        ImagePipeline.setDisplayCoverageForTesting(laptop)
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("display.jpg")
        try writeJPEG(to: url, width: 300, height: 200, orientation: 1)
        let photo = try scannedItem(at: url)
        let gate = OrderedGate(timeout: 30)
        defer { gate.releaseAll() }
        let calls = CallCounter()
        let fullPixels = try solidImage(width: 64, height: 64, color: CGColor(red: 0, green: 0, blue: 1, alpha: 1))
        let thumbnailPixels = try solidImage(width: 8, height: 8, color: CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        let pipeline = ImagePipeline(testingDiskCacheRoot: folder.appendingPathComponent("cache")) { _, bound in
            guard bound == ImagePipeline.fullPixelSize else { return thumbnailPixels }
            let call = calls.next()
            _ = gate.work("fit-\(call)")
            return call == 2 ? nil : fullPixels
        }
        _ = await pipeline.thumbnail(for: photo)
        gate.release("fit-1")
        let warm = await pipeline.fullImage(for: photo)
        XCTAssertNotNil(warm)
        var reports: [PhotoRepresentation] = []
        let host = NSHostingView(rootView: FullImageView(
            item: photo, zoomMode: .constant(.fit), actualSizeViewport: ActualSizeViewport(),
            onZoomToActual: { _ in }, onZoomToFit: {},
            onRepresentation: { representation, _ in reports.append(representation) }, imagePipeline: pipeline))
        let window = NSWindow(contentRect: CGRect(x: -20000, y: -20000, width: 500, height: 400),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        // Mount offscreen below existing windows; never activate or take focus.
        window.order(.below, relativeTo: 0)
        defer { window.orderOut(nil); window.contentView = nil; window.close() }
        try await eventually { host.layoutSubtreeIfNeeded(); return reports.last == .preview }
        let initialPixels = try assertFullPreviewPixels(in: host)
        ImagePipeline.setDisplayCoverageForTesting(CGSize(width: 5120, height: 2880))
        try await eventually { host.layoutSubtreeIfNeeded(); return calls.value == 2 && reports.last == .loadingPreview }
        XCTAssertNil(pipeline.cachedFullImage(for: photo), "the smaller tier must not satisfy a larger display")
        // The full image is blue, its cached thumbnail red. Sample the mounted
        // pixels so a blank pane or thumbnail-quality flash fails this test.
        try assertFullPreviewPixels(in: host, matching: initialPixels)
        try await Task.sleep(for: .milliseconds(60))
        try assertFullPreviewPixels(in: host, matching: initialPixels)
        // Return to the warm tier while the large-tier worker is still blocked.
        ImagePipeline.setDisplayCoverageForTesting(laptop)
        try await eventually { host.layoutSubtreeIfNeeded(); return reports.last == .preview }
        let settledCount = reports.count
        gate.release("fit-2")
        await pipeline.waitForFullWorkForTesting()
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(reports.last, .preview, "the retired tier's late failure must not replace the warm preview")
        XCTAssertEqual(reports.count, settledCount)
        XCTAssertEqual(calls.value, 2)
        try assertFullPreviewPixels(in: host, matching: initialPixels)
        await pipeline.waitForPendingDiskWrites()
    }

    func testFullCacheKeysCarrySizeTierAndKeepRevisionAndDecoderIdentity() {
        let laptop = CGSize(width: 3024, height: 1964)
        let jpeg = item("a.JPG"), raf = item("a.RAF"), jxl = item("a.jxl"), heic = item("a.HEIC")
        func key(_ item: PhotoItem, _ mode: RawDisplayMode = .fast, _ coverage: CGSize? = laptop, _ decoder: AppleRawDecoder = .appleDefault) -> String {
            ImagePipeline.fullCacheKey(for: item, mode: mode, decoder: decoder,
                                       sizing: FitDecodeSizing(item: item, mode: mode, coverage: coverage))
        }
        for item in [jpeg, raf, jxl, heic] { XCTAssertTrue(key(item).hasPrefix(ImagePipeline.cacheKey(for: item))) }
        // Only a display change, never a window resize, changes the JPEG tier.
        XCTAssertNotEqual(key(jpeg), key(jpeg, .fast, CGSize(width: 5120, height: 2880)))
        XCTAssertEqual(key(jpeg, .fast, nil), ImagePipeline.cacheKey(for: jpeg))
        XCTAssertEqual(key(raf), key(raf, .fast, nil), "RAF previews do not depend on the display")
        XCTAssertNotEqual(key(raf), ImagePipeline.cacheKey(for: raf))
        // Formats without a measured gain keep their keys and bounded decode.
        XCTAssertEqual(key(jxl), ImagePipeline.cacheKey(for: jxl))
        XCTAssertEqual(key(heic), ImagePipeline.cacheKey(for: heic))
        XCTAssertEqual(FitDecodeSizing(item: jxl, mode: .fast, coverage: laptop), .bounded)
        // RAW renders keep the decoder-specific key and the bounded request.
        XCTAssertEqual(FitDecodeSizing(item: raf, mode: .raw, coverage: laptop), .bounded)
        XCTAssertNotEqual(key(raf, .raw, laptop, .appleDefault), key(raf, .raw, laptop, .raw9))
        let replaced = PhotoItem(primaryFile: PhotoFile(id: "a.JPG", url: jpeg.primaryURL, captureDate: nil, cameraModel: nil,
                                                        lensModel: nil, fileSize: 2, scannedIdentity: nil))
        XCTAssertNotEqual(key(jpeg), key(replaced), "content revision stays in the key")
    }

    func testExactScaleDecodeAppliesOrientation() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        // Stored 7680×5120, EXIF orientation 6: displayed 5120×7680.
        let url = folder.appendingPathComponent("rotated.jpg")
        try writeJPEG(to: url, width: 7680, height: 5120, orientation: 6)
        let image = try XCTUnwrap(ImagePipeline.decodeFitImage(url: url, sizing: .exactScale(coverage: CGSize(width: 3024, height: 1964))))
        XCTAssertEqual(image.width, 2560)
        XCTAssertEqual(image.height, 3840)
        let bounded = try XCTUnwrap(ImagePipeline.decodeFitImage(url: url, sizing: .bounded))
        XCTAssertEqual(bounded.width, 2731)
        XCTAssertEqual(bounded.height, 4096)
    }

    func testEmbeddedPreviewSizingKeepsUndersizedFallback() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("thumbnail.jpg")
        try writeJPEG(to: url, width: 3000, height: 2000, orientation: 1, embedThumbnail: true)
        let image = try XCTUnwrap(ImagePipeline.decodeFitImage(url: url, sizing: .embeddedPreview))
        XCTAssertEqual(image.width, 3000, "a tiny embedded thumbnail must fall back to a full decode")
    }

    func testReducedFitRejectsEmbeddedPreviewBelowOldAcceptanceThreshold() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("medium-preview.jpg")
        try writeJPEGWithEmbeddedPreview(to: url, previewWidth: 3500)
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        let embedded = try XCTUnwrap(CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
            kCGImageSourceThumbnailMaxPixelSize: 3840,
        ] as CFDictionary))
        XCTAssertEqual(embedded.width, 3500, "fixture must exercise the old 90%-of-reduced-request hole")
        let fit = try XCTUnwrap(ImagePipeline.decodeFitImage(url: url, sizing: .exactScale(coverage: CGSize(width: 3024, height: 1964))))
        XCTAssertEqual(fit.width, 3840, "reject the embedded 3,500 pixels and decode the exact half scale")
        XCTAssertGreaterThanOrEqual(CGFloat(fit.width), 0.9 * ImagePipeline.fullPixelSize)
    }

    func testRAFFastSizingStillReturnsLargeEmbeddedPreviewWithoutResampling() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        // Exercise RAF's ImageIO preview branch with a synthetic embedded JPEG.
        let url = folder.appendingPathComponent("camera-preview.jpg")
        try writeJPEGWithEmbeddedPreview(to: url, previewWidth: 4416)
        let fit = try XCTUnwrap(ImagePipeline.decodeFitImage(url: url, sizing: .embeddedPreview))
        XCTAssertEqual(fit.width, 4416, "the camera preview must still bypass the 4,096-pixel full fallback")
    }

    // MARK: Zoom readout

    func testHeaderPixelSizeMatchesOrientedRecipeWithoutBuildingIt() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        for orientation in 1...8 {
            let url = folder.appendingPathComponent("o\(orientation).jpg")
            try writeJPEG(to: url, width: 300, height: 200, orientation: orientation)
            let recipe = try XCTUnwrap(CIImage(contentsOf: url, options: [.applyOrientationProperty: true]))
            XCTAssertEqual(HighResolutionImagePipeline.orientedPixelSize(url: url), recipe.extent.integral.size, "orientation \(orientation)")
        }
        let url = folder.appendingPathComponent("o6.jpg")
        let photo = try scannedItem(at: url)
        let recipes = CallCounter()
        let pipeline = HighResolutionImagePipeline(testingSourceConcurrency: 1) { _, _, _ in
            recipes.increment()
            return nil
        }
        let size = await pipeline.pixelSize(for: photo)
        XCTAssertEqual(size, CGSize(width: 200, height: 300))
        XCTAssertEqual(recipes.value, 0, "the readout must not build a recipe")
        XCTAssertFalse(pipeline.sourceIsCachedForTesting(for: photo))
    }

    func testHeaderPixelSizeRejectsFileReplacedAfterScan() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("replaced.jpg")
        try writeJPEG(to: url, width: 300, height: 200, orientation: 1)
        let photo = try scannedItem(at: url)
        let replacement = folder.appendingPathComponent("new.jpg")
        try writeJPEG(to: replacement, width: 600, height: 200, orientation: 1)
        _ = try FileManager.default.replaceItemAt(url, withItemAt: replacement)
        let pipeline = HighResolutionImagePipeline(testingSourceConcurrency: 1) { _, _, _ in nil }
        let size = await pipeline.pixelSize(for: photo)
        XCTAssertNil(size)
    }

    // MARK: Ordered, one-lane prefetch

    func testFullPrefetchRunsInCallerOrderOnOneLane() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let gate = OrderedGate()
        defer { gate.releaseAll() }
        let coordinator = ForegroundWorkCoordinator(quietInterval: .zero)
        let pipeline = ImagePipeline(testingDiskCacheRoot: folder, fullConcurrency: 2, foregroundWork: coordinator) { url, _ in
            gate.work(url.lastPathComponent)
        }
        let photos = ["p1.JPG", "p2.JPG", "p3.JPG", "m1.JPG"].map(item)
        let lease = pipeline.prefetchFullImages(items: photos)
        defer { lease.cancel() }
        for expected in 1...4 {
            try await eventually { gate.started.count == expected }
            XCTAssertEqual(gate.active, 1, "neighbours never hold both lanes")
            gate.releaseOne()
        }
        await lease.value
        XCTAssertEqual(gate.started, ["p1.JPG", "p2.JPG", "p3.JPG", "m1.JPG"])
    }

    func testAbandonedNeighbourKeepsOnlyOneLaneAndForegroundUsesTheOther() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let gate = OrderedGate()
        defer { gate.releaseAll() }
        let coordinator = ForegroundWorkCoordinator(quietInterval: .zero)
        let pipeline = ImagePipeline(testingDiskCacheRoot: folder, fullConcurrency: 2, foregroundWork: coordinator) { url, _ in
            gate.work(url.lastPathComponent)
        }
        let first = pipeline.prefetchFullImages(items: [item("old.JPG")])
        try await eventually { gate.started == ["old.JPG"] }
        first.cancel()
        await first.value
        // The cancelled decode still executes; the next neighbour parks.
        let second = pipeline.prefetchFullImages(items: [item("next.JPG")])
        defer { second.cancel() }
        try await eventually { pipeline.prefetchLaneForTesting.parked == 1 }
        let current = Task { await pipeline.fullImage(for: item("current.JPG")) }
        try await eventually { gate.started == ["old.JPG", "current.JPG"] }
        gate.release("current.JPG")
        _ = await current.value
        XCTAssertEqual(gate.started, ["old.JPG", "current.JPG"])
        gate.release("old.JPG")
        try await eventually { gate.started == ["old.JPG", "current.JPG", "next.JPG"] }
        gate.release("next.JPG")
        await second.value
        try await eventually { !pipeline.prefetchLaneForTesting.held }
    }

    func testPromotedNeighbourFreesTheLaneForTheNext() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let gate = OrderedGate()
        defer { gate.releaseAll() }
        let coordinator = ForegroundWorkCoordinator(quietInterval: .zero)
        let pipeline = ImagePipeline(testingDiskCacheRoot: folder, fullConcurrency: 2, foregroundWork: coordinator) { url, _ in
            gate.work(url.lastPathComponent)
        }
        let a = pipeline.prefetchFullImages(items: [item("a.JPG")])
        try await eventually { gate.started == ["a.JPG"] }
        let b = pipeline.prefetchFullImages(items: [item("b.JPG")])
        defer { a.cancel(); b.cancel() }
        try await eventually { pipeline.prefetchLaneForTesting.parked == 1 }
        // Navigating onto the running neighbour promotes it.
        let current = Task { await pipeline.fullImage(for: item("a.JPG")) }
        try await eventually { gate.started == ["a.JPG", "b.JPG"] }
        gate.releaseAll()
        _ = await current.value
        await a.value
        await b.value
    }

    func testReplacingWindowJoinsRunningDecodeBeforeReleasingPrevious() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let gate = OrderedGate()
        defer { gate.releaseAll() }
        let coordinator = ForegroundWorkCoordinator(quietInterval: .zero)
        let pipeline = ImagePipeline(testingDiskCacheRoot: folder, fullConcurrency: 2, foregroundWork: coordinator) { url, _ in
            gate.work(url.lastPathComponent)
        }
        let next = item("next.JPG")
        let old = pipeline.prefetchFullImages(items: [next])
        try await eventually { gate.started == ["next.JPG"] }
        // Navigation onto the running neighbour: the new window owns it first.
        let window = pipeline.prefetchFullImages(items: [], after: next, replacing: old)
        await old.value
        XCTAssertEqual(pipeline.decodeWaiterCountForTesting(for: next, full: true), 1)
        gate.releaseAll()
        await window.value
        XCTAssertNotNil(pipeline.cachedFullImage(for: next))
        XCTAssertEqual(gate.started, ["next.JPG"], "the running decode must not be discarded and repeated")
    }

    func testCancellationBetweenHandoffAndSubmissionStartsThirdWaiter() async throws {
        for sources in [false, true] {
            let folder = try temporaryFolder()
            defer { try? FileManager.default.removeItem(at: folder) }
            let workers = OrderedGate(), handoff = OrderedGate()
            defer { workers.releaseAll(); handoff.releaseAll() }
            let coordinator = ForegroundWorkCoordinator(quietInterval: .zero)
            let prefetch: ([PhotoItem]) -> Task<Void, Never>
            let lane: () -> (held: Bool, parked: Int)
            let drain: () async -> Void
            if sources {
                let pipeline = HighResolutionImagePipeline(testingSourceConcurrency: 2, foregroundWork: coordinator) { revision, key, decoder in
                    _ = workers.work(revision.url.lastPathComponent)
                    return ZoomImageSource(key: key, image: CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 1, height: 1)),
                                           pixelSize: CGSize(width: 1, height: 1), sourceRevision: revision, decoder: decoder)
                }
                pipeline.beforePrefetchHandoffSubmissionForTesting = { _ = handoff.work("handoff") }
                prefetch = { pipeline.prefetchSources(items: $0, decoder: .appleDefault) }
                lane = { pipeline.prefetchLaneForTesting }
                drain = { await pipeline.waitForSourceWorkForTesting() }
            } else {
                let pipeline = ImagePipeline(testingDiskCacheRoot: folder, fullConcurrency: 2, foregroundWork: coordinator) { url, _ in
                    workers.work(url.lastPathComponent)
                }
                pipeline.beforePrefetchHandoffSubmissionForTesting = { _ = handoff.work("handoff") }
                prefetch = { pipeline.prefetchFullImages(items: $0) }
                lane = { pipeline.prefetchLaneForTesting }
                drain = { await pipeline.waitForFullWorkForTesting() }
            }
            let a = prefetch([item("a.JPG")])
            let b: Task<Void, Never>, c: Task<Void, Never>
            defer { a.cancel() }
            try await eventually { workers.started == ["a.JPG"] }
            b = prefetch([item("b.JPG")])
            defer { b.cancel() }
            try await eventually { lane().parked == 1 }
            c = prefetch([item("c.JPG")])
            defer { c.cancel() }
            try await eventually { lane().parked == 2 }
            workers.release("a.JPG")
            try await eventually { handoff.started == ["handoff"] }
            // B owns the lane but has not reached submit. C is still parked.
            b.cancel()
            await b.value
            try await eventually { workers.started == ["a.JPG", "c.JPG"] }
            handoff.releaseAll()
            workers.releaseAll()
            await a.value
            await c.value
            await drain()
            try await eventually { !lane().held && lane().parked == 0 }
            XCTAssertFalse(workers.started.contains("b.JPG"))
        }
    }

    func testLeavingGalleryAndRetiringSessionClearYieldImmediately() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "louppe-yield-\(UUID())"))
        let store = SessionStore(reviewDefaults: defaults)
        let pipeline = ImagePipeline.shared
        defer { pipeline.cancelWholeImageThumbnailYield() }
        store.viewMode = .gallery
        pipeline.yieldWholeImageThumbnails(to: item("grid-transition.jxl"), mode: .fast, decoder: .appleDefault)
        XCTAssertNotNil(pipeline.wholeImageYieldForTesting.generation)
        store.viewMode = .grid
        XCTAssertNil(pipeline.wholeImageYieldForTesting.generation)
        XCTAssertEqual(pipeline.wholeImageYieldForTesting.width, ImagePipeline.thumbnailLaneWidth)
        store.viewMode = .gallery
        pipeline.yieldWholeImageThumbnails(to: item("session-transition.jxl"), mode: .fast, decoder: .appleDefault)
        XCTAssertNotNil(pipeline.wholeImageYieldForTesting.generation)
        store.phase = .scanning(found: 0)
        XCTAssertNil(pipeline.wholeImageYieldForTesting.generation)
        XCTAssertEqual(pipeline.wholeImageYieldForTesting.width, ImagePipeline.thumbnailLaneWidth)
    }

    func testYieldDeadlineWidensBacklogDuringActiveFitAndRejectsOldGeneration() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let gate = OrderedGate()
        defer { gate.releaseAll() }
        let pipeline = ImagePipeline(testingDiskCacheRoot: folder) { url, _ in gate.work(url.lastPathComponent) }
        let photo = item("current.jxl")
        pipeline.yieldWholeImageThumbnails(to: photo, mode: .fast, decoder: .appleDefault)
        let oldGeneration = try XCTUnwrap(pipeline.wholeImageYieldForTesting.generation)
        let current = Task { await pipeline.fullImage(for: photo) }
        defer { current.cancel() }
        try await eventually { gate.started == ["current.jxl"] }
        pipeline.yieldWholeImageThumbnails(to: item("new-current.jxl"), mode: .fast, decoder: .appleDefault)
        let generation = try XCTUnwrap(pipeline.wholeImageYieldForTesting.generation)
        let thumbs = ["a.jxl", "b.jxl"].map { name in Task { await pipeline.thumbnail(for: item(name)) } }
        defer { thumbs.forEach { $0.cancel() } }
        try await eventually { gate.started.count == 2 }
        pipeline.expireWholeImageYieldForTesting(generation: oldGeneration)
        XCTAssertEqual(pipeline.wholeImageYieldForTesting.generation, generation)
        XCTAssertEqual(pipeline.wholeImageYieldForTesting.width, 1)
        pipeline.expireWholeImageYieldForTesting(generation: generation)
        try await eventually { gate.started.count == 3 }
        XCTAssertNil(pipeline.wholeImageYieldForTesting.generation)
        XCTAssertEqual(gate.active, 3, "the deadline widens the backlog while Fit is still executing")
        gate.releaseAll()
        _ = await current.value
        for task in thumbs { _ = await task.value }
        await pipeline.waitForPendingDiskWrites()
    }

    func testGalleryNavigationYieldsWholeImageThumbnailsUntilDeadline() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let gate = OrderedGate()
        defer { gate.releaseAll() }
        let pipeline = ImagePipeline(testingDiskCacheRoot: folder) { url, _ in gate.work(url.lastPathComponent) }
        pipeline.yieldWholeImageThumbnails(to: item("current.jxl"), mode: .fast, decoder: .appleDefault)
        let thumbnails = ["a.jxl", "b.jxl", "c.jxl"].map { name in Task { await pipeline.thumbnail(for: item(name)) } }
        defer { thumbnails.forEach { $0.cancel() } }
        try await eventually { gate.started.count == 1 }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(gate.active, 1, "whole-image thumbnails start one at a time while the visible photo decodes")
        // No visible decode arrives: the one-second cap restores the lane,
        // which is only two wide on small machines such as CI runners.
        let restored = min(3, ImagePipeline.thumbnailLaneWidth)
        try await eventually { gate.started.count == restored }
        XCTAssertEqual(gate.active, restored)
        gate.releaseAll()
        for task in thumbnails { _ = await task.value }
        // Other formats never yield.
        pipeline.yieldWholeImageThumbnails(to: item("current2.jxl"), mode: .fast, decoder: .appleDefault)
        let jpegs = ["d.JPG", "e.JPG"].map { name in Task { await pipeline.thumbnail(for: item(name)) } }
        for task in jpegs { _ = await task.value }
    }

    /// The photo is sharp, but the next one still decodes: tiles keep to one
    /// lane until it ends, and only then spread out.
    func testWholeImageThumbnailsYieldToTheNextPhotoToo() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let gate = OrderedGate()
        defer { gate.releaseAll() }
        let coordinator = ForegroundWorkCoordinator(quietInterval: .zero)
        let pipeline = ImagePipeline(testingDiskCacheRoot: folder, fullConcurrency: 2, foregroundWork: coordinator) { url, _ in
            gate.work(url.lastPathComponent)
        }
        let photo = item("current.jxl")
        pipeline.yieldWholeImageThumbnails(to: photo, mode: .fast, decoder: .appleDefault)
        let current = Task { await pipeline.fullImage(for: photo) }
        let window = pipeline.prefetchFullImages(items: [item("next.jxl")], after: photo)
        defer { window.cancel() }
        let tiles = ["a.jxl", "b.jxl", "c.jxl"].map { name in Task { await pipeline.thumbnail(for: item(name)) } }
        defer { tiles.forEach { $0.cancel() } }
        try await eventually { gate.started.contains("current.jxl") }
        // The yield holds for 150 ms after navigation whatever finishes.
        try await Task.sleep(for: .milliseconds(200))
        gate.release("current.jxl")
        _ = await current.value
        try await eventually { gate.started.contains("next.jxl") }
        XCTAssertNotNil(pipeline.wholeImageYieldForTesting.generation)
        XCTAssertEqual(pipeline.wholeImageYieldForTesting.width, 1)
        gate.release("next.jxl")
        await window.value
        XCTAssertNil(pipeline.wholeImageYieldForTesting.generation)
        XCTAssertEqual(pipeline.wholeImageYieldForTesting.width, ImagePipeline.thumbnailLaneWidth)
        gate.releaseAll()
        for tile in tiles { _ = await tile.value }
        await pipeline.waitForPendingDiskWrites()
    }

    func testSourcePrefetchWaitsForAdmissionAndRunsOnOneLane() async throws {
        let coordinator = ForegroundWorkCoordinator(maximumDeferral: .seconds(10))
        let demand = coordinator.beginForegroundDemand()
        let gate = OrderedGate()
        defer { gate.releaseAll(); demand.finish() }
        let pipeline = HighResolutionImagePipeline(testingSourceConcurrency: 2, foregroundWork: coordinator) { revision, key, decoder in
            _ = gate.work(revision.url.lastPathComponent)
            return ZoomImageSource(key: key, image: CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 1, height: 1)),
                                   pixelSize: CGSize(width: 1, height: 1), sourceRevision: revision, decoder: decoder)
        }
        let photos = ["p1.JPG", "p2.JPG", "m1.JPG"].map(item)
        let lease = pipeline.prefetchSources(items: photos, decoder: .appleDefault)
        defer { lease.cancel() }
        try await eventually { coordinator.waitingCountForTesting == 1 }
        XCTAssertTrue(gate.started.isEmpty, "neighbour recipes wait for background admission")
        demand.finish()
        for expected in 1...3 {
            try await eventually { gate.started.count == expected }
            XCTAssertEqual(gate.active, 1)
            gate.releaseOne()
        }
        await lease.value
        XCTAssertEqual(gate.started, ["p1.JPG", "p2.JPG", "m1.JPG"])
    }

    /// Going to Fit and back finds the recipe, and so do three quick presses:
    /// prefetch never pushes out the photo on screen or one of its neighbours.
    func testActualSizeWindowKeepsFiveRecipes() async throws {
        for (type, bytes) in [("JPG", 160_000_000), ("RAF", 0), ("jxl", 160_000_000)] {
            let gate = OrderedGate()
            gate.releaseAll()
            let pipeline = recipePipeline(gate) { _ in bytes }
            let photos = (0..<40).map { item("p\($0).\(type)") }
            func cached(around position: Int) -> [Int] {
                (-4...4).filter { pipeline.sourceIsCachedForTesting(for: photos[position + $0]) }
            }
            for position in 10...20 {
                _ = await pipeline.source(for: photos[position])
                XCTAssertTrue(pipeline.sourceIsCachedForTesting(for: photos[position]))
                // More neighbours than fit.
                let neighbours = (SessionStore.actualSizeOffsets(direction: 1) + [4]).map { photos[position + $0] }
                await pipeline.prefetchSources(items: neighbours, around: photos[position], decoder: .appleDefault).value
                XCTAssertEqual(cached(around: position), [-1, 0, 1, 2, 3], "\(type) p\(position)")
            }
            // Five for the first window, the farthest last, then one a step.
            XCTAssertEqual(gate.started, [10, 11, 12, 9, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23].map { "p\($0).\(type)" })
            // A photo from elsewhere takes the place of the farthest one.
            _ = await pipeline.source(for: photos[35])
            XCTAssertEqual(cached(around: 20), [-1, 0, 1, 2], type)
        }
    }

    /// Four decoded photos are kept whatever their size, a fifth only while
    /// all of them fit in the limit.
    func testLargePhotosKeepFourRecipes() async throws {
        let share = HighResolutionImagePipeline.fifthDecodedByteLimit / 5
        for type in ["jxl", "TIF", "HEIC", "JPG"] {
            // The size of each photo, and of the farthest one, which only its recipe tells.
            for (bytes, farthest, builds) in [(share, share, 5), (share + 1, share + 1, 4), (share, share + 1, 5)] {
                let gate = OrderedGate()
                gate.releaseAll()
                let pipeline = recipePipeline(gate) { $0 == "p13.\(type)" ? farthest : bytes }
                let photos = (0..<20).map { item("p\($0).\(type)") }, what = "\(type), \(bytes), \(farthest)"
                _ = await pipeline.source(for: photos[10])
                let neighbours = SessionStore.actualSizeOffsets(direction: 1).map { photos[10 + $0] }
                // The window restarts on every mark, zoom and filter change.
                for _ in 0..<3 {
                    await pipeline.prefetchSources(items: neighbours, around: photos[10], decoder: .appleDefault).value
                }
                for position in 9...12 {
                    XCTAssertTrue(pipeline.sourceIsCachedForTesting(for: photos[position]), "p\(position), \(what)")
                }
                XCTAssertEqual(pipeline.sourceIsCachedForTesting(for: photos[13]), bytes == share && farthest == share, what)
                XCTAssertEqual(gate.started.count, builds, "a photo that can't be kept isn't decoded again, \(what)")
                // Back in Fit, a dwell on the farthest photo keeps its recipe.
                await pipeline.warmSource(for: photos[13])
                for position in 10...13 {
                    XCTAssertTrue(pipeline.sourceIsCachedForTesting(for: photos[position]), "p\(position) after a dwell, \(what)")
                }
            }
        }
    }

    /// A RAW recipe holds nothing, but as a fifth it would have to go again
    /// while the other four are too large.
    func testARawPhotoBehindLargeOnesIsNotBuilt() async throws {
        let limit = HighResolutionImagePipeline.fifthDecodedByteLimit
        for (bytes, builds) in [(limit / 4, 5), (limit / 4 + 1, 4)] {
            let gate = OrderedGate()
            gate.releaseAll()
            let pipeline = recipePipeline(gate) { $0.hasSuffix("RAF") ? 0 : bytes }
            let photos = (0..<20).map { item("p\($0).\($0 == 13 ? "RAF" : "TIF")") }
            _ = await pipeline.source(for: photos[10])
            let neighbours = SessionStore.actualSizeOffsets(direction: 1).map { photos[10 + $0] }
            for _ in 0..<2 {
                await pipeline.prefetchSources(items: neighbours, around: photos[10], decoder: .appleDefault).value
            }
            XCTAssertEqual(gate.started.count, builds)
            XCTAssertEqual(pipeline.sourceIsCachedForTesting(for: photos[13]), builds == 5)
        }
    }

    /// The third photo ahead is ready on 61 MP cameras, not on 102 MP ones.
    func testFiveCameraPhotosFitByTheirRealSize() async throws {
        for (type, width, height, depth, fits) in [("JPG", 9504, 6336, 8, true), ("JPG", 11648, 8736, 8, false),
                                                   ("HIF", 7728, 5152, 10, true), ("HIF", 11648, 8736, 10, false)] {
            let bytes = HighResolutionImagePipeline.decodedByteCount(CGSize(width: width, height: height), depth: depth, ext: type.lowercased())
            let gate = OrderedGate()
            gate.releaseAll()
            let pipeline = recipePipeline(gate) { _ in bytes }
            let photos = (0..<20).map { item("p\($0).\(type)") }
            _ = await pipeline.source(for: photos[10])
            let neighbours = SessionStore.actualSizeOffsets(direction: 1).map { photos[10 + $0] }
            await pipeline.prefetchSources(items: neighbours, around: photos[10], decoder: .appleDefault).value
            XCTAssertEqual(pipeline.sourceIsCachedForTesting(for: photos[13]), fits, "\(type), \(width) wide")
        }
    }

    func testDecodedBytesFollowTheDepth() async throws {
        let size = CGSize(width: 10, height: 6)
        for (ext, eight, ten) in [("jpg", 180, 480), ("jpeg", 180, 480), ("heic", 180, 240), ("heif", 180, 240), ("hif", 180, 240), ("tif", 240, 480), ("jxl", 240, 480)] {
            XCTAssertEqual(HighResolutionImagePipeline.decodedByteCount(size, depth: 8, ext: ext), eight, ext)
            XCTAssertEqual(HighResolutionImagePipeline.decodedByteCount(size, depth: 10, ext: ext), ten, ext)
            XCTAssertEqual(HighResolutionImagePipeline.decodedByteCount(size, depth: nil, ext: ext), 480, "\(ext), unknown counts as the largest")
        }

        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        for (bits, expected) in [(8, 240), (16, 480)] {
            let context = try XCTUnwrap(CGContext(data: nil, width: 10, height: 6, bitsPerComponent: bits, bytesPerRow: 0,
                                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | (bits == 16 ? CGBitmapInfo.byteOrder16Little.rawValue : 0)))
            let url = folder.appendingPathComponent("\(bits).tif")
            let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, "public.tiff" as CFString, 1, nil))
            CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
            XCTAssertTrue(CGImageDestinationFinalize(destination))
            let source = await HighResolutionImagePipeline.shared.source(for: try scannedItem(at: url))
            XCTAssertEqual(source?.decodedByteCount, expected, "\(bits)-bit TIFF")
        }
    }

    func testNeighbourWindowFollowsDirectionOfTravel() {
        XCTAssertEqual(SessionStore.neighbourOffsets(direction: 1), [1, 2, 3, -1])
        XCTAssertEqual(SessionStore.neighbourOffsets(direction: -1), [-1, -2, -3, 1])
        XCTAssertEqual(SessionStore.neighbourOffsets(direction: 0), [1, -1, 2, 3], "a jump has no direction yet")
        XCTAssertEqual(SessionStore.actualSizeOffsets(direction: 1), [1, 2, -1, 3])
        XCTAssertEqual(SessionStore.actualSizeOffsets(direction: -1), [-1, -2, 1, -3])
        XCTAssertEqual(SessionStore.actualSizeOffsets(direction: 0), [1, -1, 2, 3])
    }

    /// Only four near-square photos of 81 MiB fit in the cache. The last
    /// neighbour makes room, so a step forward still decodes one photo.
    func testPhotoOnScreenStaysCachedWhenItsNeighboursDoNotAllFit() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let gate = OrderedGate()
        gate.releaseAll()
        let decoded = try solidImage(width: 256, height: 256, color: CGColor(gray: 0.5, alpha: 1))
        let surface = try XCTUnwrap(ImagePipeline.surfaceBacked(decoded))
        let pipeline = ImagePipeline(testingDiskCacheRoot: folder, foregroundWork: ForegroundWorkCoordinator(quietInterval: .zero),
                                     fullCacheByteLimit: surface.bytesPerRow * surface.height * 9 / 2) { url, _ in
            _ = gate.work(url.lastPathComponent)
            return decoded
        }
        let photos = (0..<30).map { item("p\($0).jpg") }
        for position in 10...20 {
            _ = await pipeline.fullImage(for: photos[position])
            let neighbours = SessionStore.neighbourOffsets(direction: 1).map { photos[position + $0] }
            await pipeline.prefetchFullImages(items: neighbours, after: photos[position]).value
            XCTAssertNotNil(pipeline.cachedFullImage(for: photos[position]), "p\(position) is on screen")
            XCTAssertNotNil(pipeline.cachedFullImage(for: photos[position + 1]), "p\(position + 1) comes next")
        }
        // Five for the first window, one it had no room for, then one a step.
        XCTAssertEqual(gate.started.count, 5 + 1 + 10, "\(gate.started)")
    }

    // MARK: The session's window

    func testSessionPreparesActualSizeAroundThePhotoOnScreen() async throws {
        let session = try await gatedSession(photos: 9)
        defer { session.close() }
        session.gate.releaseAll()
        let store = session.store, pipeline = HighResolutionImagePipeline.shared
        store.setIndex(3)
        store.setIndex(4)
        _ = await pipeline.source(for: store.items[4])
        store.zoomMode = .actual
        let isCached = { pipeline.sourceIsCachedForTesting(for: store.items[$0]) }
        try await eventually { [3, 5, 6, 7].allSatisfy(isCached) }
        XCTAssertTrue(isCached(4), "the photo on screen keeps its recipe")
        // Stepping back mirrors the window.
        store.goPrevious()
        try await eventually { [0, 1, 2, 4].allSatisfy(isCached) }
        XCTAssertTrue(isCached(3), "the photo on screen keeps its recipe")
    }

    func testSessionPreparesActualSizeBehindTwoVideos() async throws {
        let session = try await gatedSession(photos: 9)
        defer { session.close() }
        session.gate.releaseAll()
        let store = session.store
        for index in [4, 5] {
            store.items[index] = PhotoItem(primaryFile: PhotoFile(
                id: "p\(index).mov", url: URL(fileURLWithPath: "/private/tmp/louppe-next-photo-synthetic/p\(index).mov"),
                captureDate: nil, cameraModel: nil, lensModel: nil, fileSize: 1, scannedIdentity: nil))
        }
        store.rebuildDerivedDataForTesting()
        XCTAssertEqual(store.visibleIndices, Array(0..<9), "the videos stay between the photos")
        store.setIndex(3)
        store.zoomMode = .actual
        try await eventually {
            [2, 6].allSatisfy { HighResolutionImagePipeline.shared.sourceIsCachedForTesting(for: store.items[$0]) }
        }
    }

    func testMarkUnderDecisionFilterKeepsTheNextPhotosRunningDecode() async throws {
        let session = try await gatedSession(photos: 6)
        defer { session.close() }
        let store = session.store, gate = session.gate
        store.filter.excludedDecisionStates = [.yes, .no, .mixed]
        store.setIndex(1)
        gate.release("p1.jpg")
        try await eventually { gate.started.contains("p2.jpg") }
        XCTAssertEqual(ImagePipeline.shared.decodeWaiterCountForTesting(for: store.items[2], full: true), 1)
        store.rate(.yes)
        XCTAssertEqual(store.currentIndex, 2)
        XCTAssertFalse(store.visibleIndices.contains(1), "the marked photo leaves the Unmarked list")
        XCTAssertEqual(ImagePipeline.shared.decodeWaiterCountForTesting(for: store.items[2], full: true), 1,
                       "the filter change must not retire the running decode's only waiter")
        // Past the 60 ms debounce, so the new window has joined.
        try await Task.sleep(for: .milliseconds(150))
        gate.releaseAll()
        try await eventually { ImagePipeline.shared.cachedFullImage(for: store.items[2]) != nil }
        XCTAssertEqual(gate.started.filter { $0 == "p2.jpg" }.count, 1, "the next photo decodes once")
    }

    func testOnlySteppingBackPrefetchesBackwards() async throws {
        let session = try await gatedSession(photos: 60)
        defer { session.close() }
        let store = session.store, gate = session.gate
        gate.releaseAll()
        // The order in which the window around the new photo decodes.
        func decodes(_ count: Int, after action: () -> Void) async throws -> [String] {
            let before = gate.started.count
            action()
            try await eventually { gate.started.count >= before + count }
            return Array(gate.started[before..<(before + count)])
        }
        var order = try await decodes(5) { store.setIndex(40) }
        XCTAssertEqual(order, ["p40.jpg", "p41.jpg", "p39.jpg", "p42.jpg", "p43.jpg"])
        order = try await decodes(5) { store.setIndex(20) }
        XCTAssertEqual(order, ["p20.jpg", "p21.jpg", "p19.jpg", "p22.jpg", "p23.jpg"],
                       "a jump back says nothing about the next step")
        let before = gate.started.count
        store.goPrevious()
        try await eventually { gate.started.dropFirst(before).contains("p16.jpg") }
        XCTAssertEqual(Array(gate.started.dropFirst(before)), ["p18.jpg", "p17.jpg", "p16.jpg"], "p19 is still decoded")
        // Marking moves on, whatever the last step was.
        store.rate(.yes)
        store.rate(.yes)
        XCTAssertEqual(store.currentIndex, 21)
        try await eventually { gate.started.contains("p24.jpg") }
    }

    /// `NSCache` dropped photos the jump had just prepared, so the next step
    /// decoded them again.
    func testStepsAroundAJumpDecodeEachPhotoOnce() async throws {
        let session = try await gatedSession(photos: 60)
        defer { session.close() }
        let store = session.store, gate = session.gate
        gate.releaseAll()
        for target in [40, 30, 20] {
            store.setIndex(target)
            try await eventually { gate.started.contains("p\(target + 3).jpg") && gate.started.contains("p\(target - 1).jpg") }
            store.goNext()
            try await eventually { gate.started.contains("p\(target + 4).jpg") }
            store.goPrevious()
        }
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(gate.started.count, Set(gate.started).count, "a photo decoded twice: \(gate.started)")
    }

    func testClosingTheFolderFreesItsDecodedPhotos() async throws {
        let session = try await gatedSession(photos: 6)
        defer { session.close() }
        let store = session.store
        session.gate.releaseAll()
        store.setIndex(2)
        let photo = store.items[2]
        try await eventually { ImagePipeline.shared.cachedFullImage(for: photo) != nil }
        let source = await HighResolutionImagePipeline.shared.source(for: photo)
        XCTAssertNotNil(source)
        store.closeSession()
        try await eventually { if case .welcome = store.phase { true } else { false } }
        XCTAssertNil(ImagePipeline.shared.cachedFullImage(for: photo))
        XCTAssertFalse(HighResolutionImagePipeline.shared.sourceIsCachedForTesting(for: photo))
    }

    /// The view still waits for its photo when the folder closes.
    func testADecodeThatEndsAfterClosingStaysOutOfTheCache() async throws {
        let session = try await gatedSession(photos: 6)
        defer { session.close() }
        let store = session.store
        let photo = store.items[2]
        let view = Task { await ImagePipeline.shared.fullImage(for: photo) }
        try await eventually { session.gate.started.contains("p2.jpg") }
        store.closeSession()
        try await eventually { if case .welcome = store.phase { true } else { false } }
        session.gate.releaseAll()
        let shown = await view.value
        XCTAssertNotNil(shown)
        XCTAssertNil(ImagePipeline.shared.cachedFullImage(for: photo))
        // Only what was running at the time; opening the photo again caches it.
        _ = await ImagePipeline.shared.fullImage(for: photo)
        XCTAssertNotNil(ImagePipeline.shared.cachedFullImage(for: photo))
    }

    /// Closing a folder keeps its running decodes out of the caches. Opening
    /// it again and asking for the same photo joins that decode and keeps it.
    func testAFolderOpenedAgainKeepsTheDecodeItJoins() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        for reopens in [false, true] {
            let gate = OrderedGate()
            defer { gate.releaseAll() }
            let fit = ImagePipeline(testingDiskCacheRoot: folder, foregroundWork: ForegroundWorkCoordinator(quietInterval: .zero)) { url, _ in
                gate.work(url.lastPathComponent)
            }
            let full = HighResolutionImagePipeline(testingSourceConcurrency: 1) { revision, key, decoder in
                _ = gate.work("recipe")
                return ZoomImageSource(key: key, image: CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 1, height: 1)),
                                       pixelSize: CGSize(width: 1, height: 1), sourceRevision: revision, decoder: decoder)
            }
            let photo = item("photo.jxl")
            var waiting = [Task { _ = await fit.fullImage(for: photo) }, Task { _ = await full.source(for: photo) }]
            try await eventually { Set(gate.started) == ["photo.jxl", "recipe"] }
            fit.releaseFullImages()
            full.releaseSourcesAndTiles()
            if reopens {
                waiting += [Task { _ = await fit.fullImage(for: photo) }, Task { _ = await full.source(for: photo) }]
                try await eventually {
                    fit.decodeWaiterCountForTesting(for: photo, full: true) == 2 && full.sourceWaiterCountForTesting(for: photo) == 2
                }
            }
            gate.releaseAll()
            for task in waiting { await task.value }
            XCTAssertEqual(gate.started.count, 2, "joined, not decoded again")
            XCTAssertEqual(fit.cachedFullImage(for: photo) != nil, reopens, "Fit, opened again: \(reopens)")
            XCTAssertEqual(full.sourceIsCachedForTesting(for: photo), reopens, "100%, opened again: \(reopens)")
        }
    }

    // MARK: A jump asks for its photo at the press

    /// The main thread is blocked, so no view and no neighbour window can ask.
    private func assertRequests(_ expected: Int, for photo: PhotoItem, _ what: String = "", line: UInt = #line) {
        let count = { ImagePipeline.shared.decodeWaiterCountForTesting(for: photo, full: true) }
        if expected == 0 { usleep(80_000) }
        for _ in 0..<2_000 where count() != expected { usleep(1_000) }
        XCTAssertEqual(count(), expected, what, line: line)
    }

    func testAJumpDecodesItsPhotoOnceAndBeforeTheRedraw() async throws {
        guard NSScreen.main != nil else { throw XCTSkip("A WindowServer screen is required to mount Gallery") }
        let session = try await gatedSession(photos: 40)
        defer { session.close() }
        let originalCoverage = ImagePipeline.displayCoverage, standard = UserDefaults.standard
        let preferences = [RawDisplayMode.preferenceKey, AppleRawDecoder.preferenceKey].map { ($0, standard.object(forKey: $0)) }
        defer {
            ImagePipeline.setDisplayCoverageForTesting(originalCoverage)
            preferences.forEach { standard.set($0.1, forKey: $0.0) }
        }
        let store = session.store, gate = session.gate
        for index in [10, 35] {
            let url = store.items[index].primaryURL.deletingPathExtension().appendingPathExtension("RAF")
            try Data("not a photo".utf8).write(to: url)
            store.items[index] = try scannedItem(at: url)
        }
        store.rebuildDerivedDataForTesting()
        let host = NSHostingView(rootView: GalleryView(store: store).frame(width: 500, height: 400))
        let window = NSWindow(contentRect: CGRect(x: -20000, y: -20000, width: 500, height: 400),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.order(.below, relativeTo: 0)
        defer { window.orderOut(nil); window.contentView = nil; window.close() }
        try await eventually { host.layoutSubtreeIfNeeded(); return store.fullImageLoads == 1 }
        gate.release("p0.jpg")
        try await eventually { host.layoutSubtreeIfNeeded(); return store.fullImageLoads == 0 }

        let laptop = CGSize(width: 3024, height: 1964), desktop = CGSize(width: 5120, height: 2880)
        for (index, coverage, mode, decoder) in [(20, laptop, RawDisplayMode.fast, AppleRawDecoder.appleDefault),
                                                 (30, desktop, .fast, .appleDefault), (10, desktop, .fast, .appleDefault),
                                                 (35, laptop, .raw, .raw9)] {
            ImagePipeline.setDisplayCoverageForTesting(coverage)
            standard.set(mode.rawValue, forKey: RawDisplayMode.preferenceKey)
            standard.set(decoder.rawValue, forKey: AppleRawDecoder.preferenceKey)
            window.setContentSize(CGSize(width: 300 + index * 10, height: 300))
            // The view meets the new settings and leaves the last photo.
            try await Task.sleep(for: .milliseconds(300))
            host.layoutSubtreeIfNeeded()
            let name = store.items[index].primaryURL.lastPathComponent
            store.setIndex(index)
            for _ in 0..<2_000 where !gate.started.contains(name) { usleep(1_000) }
            XCTAssertTrue(gate.started.contains(name), "\(name) waits for the redraw")
            // The view and the window around the photo join.
            try await eventually { host.layoutSubtreeIfNeeded(); return store.fullImageLoads == 1 }
            try await Task.sleep(for: .milliseconds(150))
            gate.release(name)
            try await eventually { host.layoutSubtreeIfNeeded(); return store.fullImageLoads == 0 }
            XCTAssertEqual(gate.started.filter { $0 == name }.count, 1, "\(name) decodes once")
        }
    }

    func testOnlyAJumpInGalleryAsksAtThePress() async throws {
        let session = try await gatedSession(photos: 40)
        defer { session.close(); FullImageView.fitRequestTimingForTesting = nil }
        let store = session.store
        func check(_ what: String, _ expected: Int, isolated: Bool = true, prepare: () -> Void = {}, _ move: () -> Void) async throws {
            store.phase = .ready
            store.viewMode = .gallery
            store.zoomMode = .fit
            store.filter = PhotoFilter()
            store.applyFilter()
            store.setIndex(0)
            // Zero: every step is isolated. An hour: every step is key repeat.
            FullImageView.fitRequestTimingForTesting = (debounceNanoseconds: 0, isolatedStepInterval: isolated ? .zero : .seconds(3600))
            prepare()
            move()
            let photo = try XCTUnwrap(store.currentItem)
            XCTAssertNotEqual(store.currentIndex, 0, what)
            assertRequests(expected, for: photo, what)
            store.viewMode = .grid
            assertRequests(0, for: photo, "\(what), then Grid")
        }
        try await check("a click", 1) { store.setIndex(20) }
        try await check("a step", 1) { store.goNext() }
        try await check("a held arrow", 0, isolated: false) { store.goNext() }
        try await check("Grid", 0, prepare: { store.viewMode = .grid }) { store.setIndex(20) }
        try await check("100%", 0, prepare: { store.zoomMode = .actual }) { store.setIndex(20) }
        try await check("opening", 0, prepare: { store.phase = .scanning(found: 0) }) { store.setIndex(20) }
        try await check("entering a folder", 0, prepare: { store.archiveIsRestoringPosition = true }) { store.setIndex(20) }
        store.archiveIsRestoringPosition = false
        try await check("Use Preview", 0, prepare: { store.galleryActivity.previewFallbackRevision = store.items[20].contentRevision }) { store.setIndex(20) }
        store.galleryActivity.previewFallbackRevision = nil
        store.setIndex(0)
        store.rate(.yes)
        try await check("a filter", 0) {
            store.filter.excludedDecisionStates = [.yes]
            store.applyFilter()
        }
        let video = store.items[20].primaryURL.deletingPathExtension().appendingPathExtension("mov")
        store.items[20] = PhotoItem(primaryFile: PhotoFile(id: "p20.mov", url: video, captureDate: nil, cameraModel: nil,
                                                           lensModel: nil, fileSize: 1, scannedIdentity: nil))
        store.rebuildDerivedDataForTesting()
        try await check("a video", 0) { store.setIndex(20) }
        session.gate.releaseAll()
        _ = await ImagePipeline.shared.fullImage(for: store.items[30])
        try await check("a decoded photo", 0) { store.setIndex(30) }
        XCTAssertEqual(session.gate.started.filter { $0 == "p30.jpg" }.count, 1)
    }

    func testTheRequestFollowsThePhotoNotItsPosition() async throws {
        let session = try await gatedSession(photos: 40)
        defer { session.close(); FullImageView.fitRequestTimingForTesting = nil }
        FullImageView.fitRequestTimingForTesting = (debounceNanoseconds: 0, isolatedStepInterval: .zero)
        let store = session.store, twenty = store.items[20], twelve = store.items[12]
        store.setIndex(20)
        assertRequests(1, for: twenty)
        store.filter.excludedDecisionStates = [.yes]
        store.applyFilter()
        store.zoomMode = .small
        assertRequests(1, for: twenty, "the photo stays, and so does its decode")
        // The file was replaced: another photo in the same place.
        try writeJPEG(to: twenty.primaryURL, width: 200, height: 300, orientation: 1)
        store.items[20] = try scannedItem(at: twenty.primaryURL)
        store.applyFilter()
        assertRequests(0, for: twenty)
        store.setIndex(5)
        assertRequests(1, for: store.items[5])
        store.setIndex(12)
        assertRequests(0, for: store.items[5], "the next step retires it")
        assertRequests(1, for: store.items[12])
        store.closeSession()
        assertRequests(0, for: twelve)
    }

    // MARK: Helpers

    /// Recipes that hold as many decoded bytes as `bytes` says for the file name.
    private func recipePipeline(_ gate: OrderedGate, bytes: @escaping @Sendable (String) -> Int) -> HighResolutionImagePipeline {
        HighResolutionImagePipeline(testingSourceConcurrency: 1, foregroundWork: ForegroundWorkCoordinator(quietInterval: .zero)) { revision, key, decoder in
            let name = revision.url.lastPathComponent
            _ = gate.work(name)
            return ZoomImageSource(key: key, image: CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 1, height: 1)),
                                   pixelSize: CGSize(width: 1, height: 1), sourceRevision: revision, decoder: decoder,
                                   decodedByteCount: bytes(name))
        }
    }

    /// A ready session of real photos whose full decodes in the shared pipeline wait for the gate.
    private struct GatedSession {
        let store: SessionStore, gate: OrderedGate, close: () -> Void
    }

    private func gatedSession(photos: Int) async throws -> GatedSession {
        let folder = try temporaryFolder()
        let suite = "louppe-gated-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let gate = OrderedGate()
        let path = folder.path
        ImagePipeline.shared.beforeFullDecodeForTesting = { url in
            if url.path.hasPrefix(path) { _ = gate.work(url.lastPathComponent) }
        }
        let store = SessionStore(reviewDefaults: defaults)
        let close = {
            gate.releaseAll()
            store.phase = .welcome
            ImagePipeline.shared.beforeFullDecodeForTesting = nil
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        do {
            store.items = try (0..<photos).map { index in
                let url = folder.appendingPathComponent("p\(index).jpg")
                try writeJPEG(to: url, width: 300, height: 200, orientation: 1)
                return try scannedItem(at: url)
            }
        } catch { close(); throw error }
        store.phase = .ready
        store.rebuildDerivedDataForTesting()
        return GatedSession(store: store, gate: gate, close: close)
    }

    private func item(_ name: String) -> PhotoItem {
        PhotoItem(primaryFile: PhotoFile(id: name, url: URL(fileURLWithPath: "/private/tmp/louppe-next-photo-synthetic/\(name)"),
                                        captureDate: nil, cameraModel: nil, lensModel: nil, fileSize: 1, scannedIdentity: nil))
    }

    private func scannedItem(at url: URL) throws -> PhotoItem {
        PhotoItem(primaryFile: PhotoFile(id: url.lastPathComponent, url: url, captureDate: nil, cameraModel: nil,
                                        lensModel: nil, fileSize: 1, scannedIdentity: try FileOperationJournal.captureIdentity(at: url)))
    }

    private func temporaryFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("louppe-next-photo-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func writeJPEG(to url: URL, width: Int, height: Int, orientation: Int, embedThumbnail: Bool = false) throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.7, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try XCTUnwrap(context.makeImage())
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        var properties: [CFString: Any] = [kCGImagePropertyOrientation: orientation]
        if embedThumbnail {
            properties[kCGImageDestinationEmbedThumbnail] = true
            properties[kCGImageDestinationImageMaxPixelSize] = max(width, height)
        }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
    }

    private func solidImage(width: Int, height: Int, color: CGColor) throws -> CGImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(color)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try XCTUnwrap(context.makeImage())
    }

    @discardableResult
    private func assertFullPreviewPixels(in view: NSView, matching expected: NSColor? = nil,
                                         file: StaticString = #filePath, line: UInt = #line) throws -> NSColor {
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds), file: file, line: line)
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let color = try XCTUnwrap(bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.deviceRGB), file: file, line: line)
        XCTAssertGreaterThan(color.blueComponent, 0.9, "full-preview pixels must stay visible", file: file, line: line)
        // Color management can add a small red component to device-RGB blue.
        XCTAssertLessThan(color.redComponent, 0.2, "must not show the cached thumbnail", file: file, line: line)
        XCTAssertGreaterThan(color.alphaComponent, 0.9, "must not blank the pane", file: file, line: line)
        if let expected {
            XCTAssertEqual(color.redComponent, expected.redComponent, accuracy: 0.02, file: file, line: line)
            XCTAssertEqual(color.greenComponent, expected.greenComponent, accuracy: 0.02, file: file, line: line)
            XCTAssertEqual(color.blueComponent, expected.blueComponent, accuracy: 0.02, file: file, line: line)
        }
        return color
    }

    /// JPEG EXIF's IFD1 contains an independently encoded preview. ImageIO's
    /// automatic thumbnail writer chooses a tiny size, so construct that IFD
    /// explicitly to exercise the medium-size acceptance boundary.
    private func writeJPEGWithEmbeddedPreview(to url: URL, previewWidth: Int) throws {
        try writeJPEG(to: url, width: 7680, height: 1024, orientation: 1)
        let destinationData = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(destinationData, UTType.jpeg.identifier as CFString, 1, nil))
        let previewHeight = Int((Double(previewWidth) * 1024 / 7680).rounded())
        CGImageDestinationAddImage(destination, try solidImage(width: previewWidth, height: previewHeight,
                                                              color: CGColor(red: 1, green: 0, blue: 0, alpha: 1)),
                                  [kCGImageDestinationLossyCompressionQuality: 0.5] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let preview = destinationData as Data
        var tiff = Data()
        func u16(_ value: UInt16) { tiff.append(UInt8(value & 255)); tiff.append(UInt8(value >> 8)) }
        func u32(_ value: UInt32) { u16(UInt16(value & 65535)); u16(UInt16(value >> 16)) }
        func entry(_ tag: UInt16, _ type: UInt16, _ value: UInt32) { u16(tag); u16(type); u32(1); u32(value) }
        tiff.append(contentsOf: [0x49, 0x49]); u16(42); u32(8)
        u16(1); entry(274, 3, 1); u32(26) // IFD0 orientation, then IFD1.
        u16(5)
        entry(256, 4, UInt32(previewWidth)); entry(257, 4, UInt32(previewHeight))
        entry(259, 3, 6) // JPEG compression.
        entry(513, 4, 92); entry(514, 4, UInt32(preview.count)); u32(0)
        XCTAssertEqual(tiff.count, 92)
        tiff.append(preview)
        var payload = Data([0x45, 0x78, 0x69, 0x66, 0, 0]); payload.append(tiff)
        let segmentLength = try XCTUnwrap(UInt16(exactly: payload.count + 2), "embedded JPEG must fit one APP1 segment")
        var jpeg = Data([0xFF, 0xD8, 0xFF, 0xE1, UInt8(segmentLength >> 8), UInt8(segmentLength & 255)])
        jpeg.append(payload)
        // Drop the original APP1 so there is exactly one EXIF thumbnail source.
        let original = try Data(contentsOf: url)
        var offset = 2
        while offset + 4 <= original.count, original[offset] == 0xFF {
            let marker = original[offset + 1]
            if marker == 0xDA { break }
            let length = Int(original[offset + 2]) << 8 | Int(original[offset + 3])
            if marker != 0xE1 { jpeg.append(original[offset..<(offset + 2 + length)]) }
            offset += 2 + length
        }
        jpeg.append(original[offset...])
        try jpeg.write(to: url)
    }

    private func eventually(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(4))
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(1)) }
        XCTAssertTrue(condition(), "pipeline did not reach the expected boundary")
        if !condition() { throw NextPhotoTestError.boundaryTimeout }
    }
}

private enum NextPhotoTestError: Error { case boundaryTimeout }

private final class CallCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func increment() { lock.withLock { count += 1 } }
    func next() -> Int { lock.withLock { count += 1; return count } }
}

/// Each worker blocks until its name is released, recording start order.
private final class OrderedGate: @unchecked Sendable {
    private let timeout: TimeInterval
    init(timeout: TimeInterval = 10) { self.timeout = timeout }
    private let lock = NSLock()
    private var order: [String] = []
    private var running = 0
    private var released: Set<String> = []
    private var releaseEverything = false
    var started: [String] { lock.withLock { order } }
    var active: Int { lock.withLock { running } }

    func work(_ name: String) -> CGImage? {
        lock.withLock { order.append(name); running += 1 }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline, !lock.withLock({ releaseEverything || released.contains(name) }) {
            usleep(500)
        }
        lock.withLock { running -= 1 }
        let bytes = Data(repeating: 127, count: 4)
        guard let provider = CGDataProvider(data: bytes as CFData) else { return nil }
        return CGImage(width: 1, height: 1, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 4,
                       space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    func release(_ name: String) { lock.withLock { _ = released.insert(name) } }
    func releaseOne() { lock.withLock { if let last = order.last { released.insert(last) } } }
    func releaseAll() { lock.withLock { releaseEverything = true } }
}
