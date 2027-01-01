import AppKit
import MapKit
import SwiftUI
import XCTest
@testable import Louppe

/// Opt-in: grouping off the main thread, and what a zoom step and a frame of
/// panning cost on it, with every photo of a large archive on the map.
@MainActor
final class LouppeSpeedMapTests: XCTestCase {
    func testLargeArchivesOnTheMap() async throws {
        try SpeedBenchmark.requireEnabled()
        let report = SpeedReport(suite: "map")
        try await measure("trip-20000", places: Self.trip(20_000), report: report)
        try await measure("spot-5000", places: Array(repeating: (41.0, 12.0), count: 5_000), report: report)
        try report.finish()
    }

    /// One F or D with the map open: the decision itself, then what the map
    /// draws for it. The second must not grow with the number of pins.
    func testMarkingWithTheMapOpen() async throws {
        try SpeedBenchmark.requireEnabled()
        let report = SpeedReport(suite: "map-marking")
        var seed: UInt64 = 11
        func random() -> Double {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(seed >> 33) / Double(1 << 31)
        }
        let spread = (0..<20_000).map { _ in (latitude: 40 + random() * 8, longitude: 5 + random() * 15) }
        let spot = Array(repeating: (latitude: 41.0, longitude: 12.0), count: 20_000)
        for (name, places, size) in [("spot", spot, CGSize(width: 1400, height: 900)), ("spread", spread, CGSize(width: 600, height: 400)),
                                     ("spread", spread, CGSize(width: 1400, height: 900)), ("spread", spread, CGSize(width: 2560, height: 1400))] {
            let fixture = try SelectionInteractionFixture()
            defer { fixture.remove() }
            let store = fixture.store()
            store.items = places.enumerated().map { MapMedia.item(String(format: "P%05d.JPG", $0.offset), at: $0.element) }
            store.phase = .ready
            store.isGroupingEnabled = false
            store.rebuildDerivedDataForTesting()
            store.mapReview.allowAppleMaps()
            defer { store.mapReview.reset(); store.beginTerminationPreparation() }
            store.viewMode = .map
            let window = MapTestWindow.mount(NSHostingView(rootView: MapReviewView(store: store)), size: size)
            defer { window.contentView = nil; window.close() }
            for _ in 0..<1000 where store.mapReview.canvas?.pinsForTesting.isEmpty != false { try await Task.sleep(for: .milliseconds(10)) }
            let canvas = try XCTUnwrap(store.mapReview.canvas)
            try await Task.sleep(for: .seconds(1))
            var decision: [Double] = [], drawing: [Double] = []
            for index in 0..<40 {
                store.setIndex(index * 397 % places.count)
                canvas.update(currentIndex: store.currentIndex, selection: store.selectedIndices, isRightToLeft: false, reduceMotion: true)
                var start = ContinuousClock.now
                store.rate(index % 2 == 0 ? .yes : .no)
                decision.append(SpeedBenchmark.milliseconds(start))
                start = .now
                canvas.update(currentIndex: store.currentIndex, selection: store.selectedIndices, isRightToLeft: false, reduceMotion: true)
                drawing.append(SpeedBenchmark.milliseconds(start))
            }
            store.selectAllVisible()
            canvas.update(currentIndex: store.currentIndex, selection: store.selectedIndices, isRightToLeft: false, reduceMotion: true)
            var all: [Double] = []
            for index in 0..<6 {
                store.rate(index % 2 == 0 ? .yes : .no)
                let start = ContinuousClock.now
                canvas.update(currentIndex: store.currentIndex, selection: store.selectedIndices, isRightToLeft: false, reduceMotion: true)
                all.append(SpeedBenchmark.milliseconds(start))
            }
            let label = "map.mark.\(name).pins-\(canvas.pinsForTesting.count)"
            try report.recordObservations(name: label + ".decision", count: 40, samplesMS: decision)
            try report.recordObservations(name: label + ".map", count: 40, samplesMS: drawing)
            try report.recordObservations(name: label + ".all-20000.map", count: 6, samplesMS: all)
        }
        try report.finish()
    }

    /// 200 made-up places over a continent, each with photos within a few kilometers.
    private static func trip(_ count: Int) -> [(latitude: Double, longitude: Double)] {
        var seed: UInt64 = 7
        func random() -> Double {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(seed >> 33) / Double(1 << 31)
        }
        let centers = (0..<200).map { _ in (36 + random() * 20, -8 + random() * 32) }
        return (0..<count).map { index in
            let center = centers[index * 200 / count]
            return (center.0 + (random() - 0.5) * 0.06, center.1 + (random() - 0.5) * 0.08)
        }
    }

    private func measure(_ name: String, places: [(latitude: Double, longitude: Double)], report: SpeedReport) async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        store.items = places.enumerated().map { MapMedia.item(String(format: "P%05d.JPG", $0.offset), at: $0.element) }
        store.phase = .ready
        store.isGroupingEnabled = false
        store.rebuildDerivedDataForTesting()
        store.mapReview.allowAppleMaps()
        defer { store.mapReview.reset(); store.beginTerminationPreparation() }

        let items = store.items, visible = store.visibleIndices
        try report.measure(name: "map.\(name).points", count: items.count) { _ = MapPointSet(items: items, visibleIndices: visible) }
        let points = MapPointSet(items: items, visibleIndices: visible)
        // Every step from the whole world to a street.
        try report.measure(name: "map.\(name).group-20-steps", count: items.count) {
            for step in 8..<28 { _ = MapClusterLevel.make(points, step: step, spacing: Double(PhotoPinView.spacing), isCancelled: { false }) }
        }

        store.viewMode = .map
        let window = MapTestWindow.mount(NSHostingView(rootView: MapReviewView(store: store)), size: CGSize(width: 1400, height: 900))
        defer { window.contentView = nil; window.close() }
        let canvas = try await { () async throws -> MapCanvas in
            for _ in 0..<1000 {
                if let canvas = store.mapReview.canvas, !canvas.pinsForTesting.isEmpty { return canvas }
                try await Task.sleep(for: .milliseconds(10))
            }
            throw CancellationError()
        }()
        try await Task.sleep(for: .seconds(1))
        let fitted = canvas.visibleRect

        var mostPins = 0
        func move(to rect: WorldRect) -> Double {
            let start = ContinuousClock.now
            canvas.mapView.setVisibleMapRect(MKMapRect(rect), animated: false)
            canvas.mapView.layoutSubtreeIfNeeded()
            CATransaction.flush()
            mostPins = max(mostPins, canvas.pinsForTesting.count)
            return SpeedBenchmark.milliseconds(start)
        }
        var pans: [Double] = [], zooms: [Double] = []
        // Zoom from the fitted map to one photo and back, in steps of a pinch.
        let target = WorldPoint(store.items[store.items.count / 2].location!)
        for direction in [1, -1] {
            for step in 0..<40 {
                let scale = pow(0.75, Double(direction == 1 ? step : 40 - step))
                let width = fitted.width * scale, height = fitted.height * scale
                zooms.append(move(to: WorldRect(x: target.x - width / 2, y: target.y - height / 2, width: width, height: height)))
                try await Task.sleep(for: .milliseconds(12))
            }
        }
        // Pan at three zooms, a twentieth of the window each frame.
        for scale in [1.0, 0.2, 0.02] {
            for frame in 0..<60 {
                let width = fitted.width * scale, height = fitted.height * scale
                pans.append(move(to: WorldRect(x: target.x - width / 2 + width * 0.05 * Double(frame - 30), y: target.y - height / 2,
                                               width: width, height: height)))
                try await Task.sleep(for: .milliseconds(4))
            }
        }
        print("MAP \(name): most pins \(mostPins)")
        try report.recordObservations(name: "map.\(name).zoom-frame", count: items.count, samplesMS: zooms)
        try report.recordObservations(name: "map.\(name).pan-frame", count: items.count, samplesMS: pans)
        var steps: [Double] = []
        for index in 0..<30 {
            let start = ContinuousClock.now
            store.setIndex(index * 97 % store.items.count)
            canvas.update(currentIndex: store.currentIndex, selection: store.selectedIndices, isRightToLeft: false, reduceMotion: true)
            steps.append(SpeedBenchmark.milliseconds(start))
        }
        try report.recordObservations(name: "map.\(name).next-item", count: items.count, samplesMS: steps)
    }
}
