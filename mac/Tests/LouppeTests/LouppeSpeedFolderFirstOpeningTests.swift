#if LOUPPE_TEST_SEAMS
import AppKit
import SwiftUI
import XCTest
@testable import Louppe

/// Opt-in cold-mount measurement of a remembered nested folder. One process
/// opens one disposable archive once (run it right after a fresh attach):
/// open → first pixels of any tile, first pixels of the remembered folder,
/// worker Ready. Full `SessionView` offscreen, Grid, never ordered front.
///
/// `LOUPPE_FOLDER_FIRST_ARCHIVE`  disposable archive root (it is written to)
/// `LOUPPE_FOLDER_FIRST_STATE`    persistent folder: navigation memory, index
/// `LOUPPE_FOLDER_FIRST_TARGET`   remembered folder ID, e.g. `2026/12/18`
/// `LOUPPE_FOLDER_FIRST_PHASE`    `prime` (select the target, warm the index) or `measure`
/// `LOUPPE_FOLDER_FIRST_INDEX`    `warm` (pinned, cached preview) or `empty`
/// `LOUPPE_FOLDER_FIRST_LABEL`    free text stored with the sample
@MainActor
final class LouppeSpeedFolderFirstOpeningTests: XCTestCase {
    func testRememberedFolderFirstPixelsAfterAttach() async throws {
        try SpeedBenchmark.requireEnabled()
        let environment = ProcessInfo.processInfo.environment
        guard let archivePath = environment["LOUPPE_FOLDER_FIRST_ARCHIVE"],
              let statePath = environment["LOUPPE_FOLDER_FIRST_STATE"],
              let target = environment["LOUPPE_FOLDER_FIRST_TARGET"] else {
            throw XCTSkip("Requires an explicitly selected disposable archive")
        }
        guard NSScreen.main != nil else { throw XCTSkip("Requires WindowServer") }
        _ = NSApplication.shared
        let prime = environment["LOUPPE_FOLDER_FIRST_PHASE"] == "prime"
        let warm = environment["LOUPPE_FOLDER_FIRST_INDEX"] != "empty"
        let folder = URL(fileURLWithPath: archivePath, isDirectory: true)
        let state = URL(fileURLWithPath: statePath, isDirectory: true)
        try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
        let indexDirectory = warm ? state.appendingPathComponent("index")
            : state.appendingPathComponent("empty-index-\(UUID().uuidString)")
        let defaultsName = "LouppeSpeedFolderFirst.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: defaultsName))
        defer { defaults.removePersistentDomain(forName: defaultsName) }
        defaults.set(ViewMode.grid.rawValue, forKey: ReviewPreferences.Keys.defaultView)
        let store = SessionStore(
            persistence: SessionPersistence(backupDirectory: state.appendingPathComponent("backups")),
            reviewDefaults: defaults,
            archiveNavigationPersistence: ArchiveNavigationPersistence(
                fileURL: state.appendingPathComponent("navigation.json")))
        store.pauseQualityCueAnalysis(userInitiated: true)

        let controller = NSHostingController(rootView: SessionView(store: store))
        controller.sceneBridgingOptions = [.toolbars, .title]
        let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 1440, height: 900),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = controller
        window.setFrame(NSRect(x: -20_000, y: -20_000, width: 1440, height: 900), display: false)
        defer { window.contentViewController = nil; window.close() }
        let host = controller.view

        let targetPrefix = folder.appendingPathComponent(target, isDirectory: true).path(percentEncoded: true)
        let start = ContinuousClock.now
        let identity = try SessionPersistence.SourceFolderIdentity.capture(at: folder)
        var hooks = SessionOpeningWorker.Hooks()
        hooks.metadataIndex = ArchiveMetadataIndex(folder: folder, folderIdentity: identity,
                                                   cacheDirectory: indexDirectory, allowsOSBuildReuse: true)
        store.openingWorkerHooksForTesting = hooks
        store.openFolder(folder, expectedPinnedIdentity: warm ? PinnedFolderIdentity(source: identity) : nil)

        var firstPreview: Double?
        var previewWasCached = false
        var firstAnyPixels: Double?
        var firstTargetPixels: Double?
        var targetPixelsPhase = ""
        var ready: Double?
        var maxGap = 0.0
        // The largest gap splits into the harness's own forced layout and
        // marker walk (previous iteration) and main-actor work between polls.
        var maxGapLayout = 0.0, maxGapMarkers = 0.0, maxGapAt = 0.0
        var maxGapAfterReady = false
        var lastLayout = 0.0, lastMarkers = 0.0
        var previous = ContinuousClock.now
        let deadline = ContinuousClock.now.advanced(by: .seconds(120))
        while ContinuousClock.now < deadline {
            let gap = SpeedBenchmark.milliseconds(previous)
            if gap > maxGap {
                maxGap = gap
                maxGapLayout = lastLayout
                maxGapMarkers = lastMarkers
                maxGapAt = SpeedBenchmark.milliseconds(start)
                maxGapAfterReady = ready != nil || { if case .ready = store.phase { return true }; return false }()
            }
            previous = .now
            if firstPreview == nil, let opening = store.openingSession {
                firstPreview = SpeedBenchmark.milliseconds(start)
                previewWasCached = opening.isCached
            }
            if ready == nil, case .ready = store.phase { ready = SpeedBenchmark.milliseconds(start) }
            if let error = store.scanError { XCTFail(error); break }
            let layoutStart = ContinuousClock.now
            host.layoutSubtreeIfNeeded()
            lastLayout = SpeedBenchmark.milliseconds(layoutStart)
            let markersStart = ContinuousClock.now
            for marker in markers(in: host) where marker.value.hasImage && !marker.visibleRect.isEmpty
                && !marker.isHiddenOrHasHiddenAncestor {
                if firstAnyPixels == nil { firstAnyPixels = SpeedBenchmark.milliseconds(start) }
                if firstTargetPixels == nil, marker.value.revision.pathIdentity.hasPrefix(targetPrefix) {
                    firstTargetPixels = SpeedBenchmark.milliseconds(start)
                    targetPixelsPhase = ready == nil ? "opening" : "ready"
                }
            }
            lastMarkers = SpeedBenchmark.milliseconds(markersStart)
            if prime, ready != nil { break }
            if !prime, ready != nil, firstTargetPixels != nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertNotNil(ready, "archive did not become ready")
        if prime {
            store.selectArchiveFolder(target)
            store.viewMode = .grid
            // Let the post-Ready metadata commit and the navigation checkpoint land.
            try await Task.sleep(for: .seconds(8))
        }
        XCTAssertEqual(store.archiveSelectedFolderID, target, "the remembered folder must survive opening")
        store.beginTerminationPreparation()
        _ = await store.saveSessionForTermination()
        try await Task.sleep(for: .milliseconds(600))
        // Read after the wait: Ready's view swap closes on a later main turn.
        let metrics = store.openingMetrics
        guard !prime else { return }
        XCTAssertNotNil(firstTargetPixels, "remembered folder never showed pixels")
        let record: [String: Any] = [
            "label": environment["LOUPPE_FOLDER_FIRST_LABEL"] ?? "",
            "index": warm ? "warm" : "empty",
            "openToPreviewMS": firstPreview.map { $0 as Any } ?? NSNull(),
            "previewCached": previewWasCached,
            "openToAnyPixelsMS": firstAnyPixels.map { $0 as Any } ?? NSNull(),
            "openToTargetPixelsMS": firstTargetPixels.map { $0 as Any } ?? NSNull(),
            "targetPixelsDuring": targetPixelsPhase,
            "openToReadyMS": ready.map { $0 as Any } ?? NSNull(),
            "maxMainActorSamplingGapMS": maxGap,
            "maxGapHarnessLayoutMS": maxGapLayout,
            "maxGapHarnessMarkersMS": maxGapMarkers,
            "maxGapAtMS": maxGapAt,
            "maxGapAtReady": maxGapAfterReady,
            "physicalFiles": metrics?.physicalFileCount ?? -1,
            "stagesMS": (metrics?.secondsByStage ?? [:]).reduce(into: [String: Double]()) {
                $0[$1.key.rawValue] = ($1.value * 1000).rounded()
            },
        ]
        let line = try JSONSerialization.data(withJSONObject: record, options: [.sortedKeys])
        print("FOLDER_FIRST \(String(decoding: line, as: UTF8.self))")
        if let output = environment["LOUPPE_FOLDER_FIRST_OUTPUT"] {
            let url = URL(fileURLWithPath: output)
            if !FileManager.default.fileExists(atPath: url.path) { FileManager.default.createFile(atPath: url.path, contents: nil) }
            let handle = try FileHandle(forWritingTo: url)
            try handle.seekToEnd()
            try handle.write(contentsOf: line + Data("\n".utf8))
            try handle.close()
        }
    }

    private func markers(in view: NSView) -> [ThumbnailRenderMarker.MarkerView] {
        view.subviews.flatMap { subview -> [ThumbnailRenderMarker.MarkerView] in
            ((subview as? ThumbnailRenderMarker.MarkerView).map { [$0] } ?? []) + markers(in: subview)
        }
    }
}
#endif
