import Foundation
import XCTest
@testable import Louppe

final class MapClusteringTests: XCTestCase {
    private let spacing = 60.0

    private func set(_ places: [(Double, Double)]) -> MapPointSet {
        MapPointSet(points: places.map { WorldPoint(PhotoGPSCoordinate(latitude: $0.0, longitude: $0.1)) },
                    itemIndices: Array(places.indices))
    }

    /// A deterministic trip: dense stops joined by scattered points.
    private func trip(_ count: Int) -> MapPointSet {
        var state: UInt64 = 42
        func random() -> Double {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(state >> 33) / Double(UInt64(1) << 31)
        }
        return set((0..<count).map { index in
            let stop = Double(index * 12 / count)
            let spread = index % 5 == 0 ? 0.6 : 0.01
            return (40 + stop * 0.4 + (random() - 0.5) * spread, 10 + stop * 0.7 + (random() - 0.5) * spread)
        })
    }

    private func assertValid(_ level: MapClusterLevel, _ set: MapPointSet, line: UInt = #line) {
        XCTAssertEqual(level.members.map(Int.init).sorted(), Array(set.points.indices), "Every photo once", line: line)
        let distance = spacing / MapClusterLevel.pointsPerWorld(step: level.step)
        for (index, cluster) in level.clusters.enumerated() {
            let members = level.members(of: index)
            XCTAssertEqual(Array(members), members.sorted(), "Display order", line: line)
            XCTAssertTrue(members.allSatisfy { level.clusterByPoint[Int($0)] == Int32(index) }, line: line)
            if members.count == 1 { XCTAssertEqual(cluster.center, set.points[Int(members.first!)], line: line) }
        }
        let sorted = level.clusters.map(\.center).sorted { $0.x < $1.x }
        for (index, a) in sorted.enumerated() {
            for b in sorted[(index + 1)...] {
                if b.x - a.x >= distance { break }
                XCTAssertGreaterThanOrEqual(abs(a.y - b.y), distance, "Pins never overlap", line: line)
            }
        }
    }

    func testClustersCoverEveryPhotoAndNeverOverlap() throws {
        let set = trip(3_000)
        var previous = 0
        for step in stride(from: 0, through: MapClusterLevel.maximumStep, by: 3) {
            let level = try XCTUnwrap(MapClusterLevel.make(set, step: step, spacing: spacing))
            assertValid(level, set)
            XCTAssertGreaterThanOrEqual(level.clusters.count, previous, "Zooming in only separates")
            previous = level.clusters.count
        }
        XCTAssertGreaterThan(previous, 2_900)
        let again = try XCTUnwrap(MapClusterLevel.make(set, step: 18, spacing: spacing))
        XCTAssertEqual(again.clusters, MapClusterLevel.make(set, step: 18, spacing: spacing)?.clusters, "Same pins every time")
    }

    func testPhotosAtOneSpotStayTogetherAtEveryZoom() throws {
        let set = self.set(Array(repeating: (12.5, 45.25), count: 5_000) + [(12.6, 45.25)])
        let level = try XCTUnwrap(MapClusterLevel.make(set, step: MapClusterLevel.maximumStep, spacing: spacing))
        XCTAssertEqual(level.clusters.map(\.count), [5_000, 1])
        assertValid(level, set)
    }

    func testPhotosOnBothSidesOfTheDateLineShareAPin() throws {
        // Suva's side and the other, 200 m apart, and one well away.
        let set = self.set([(-17, 179.999), (-17, -179.999), (-17, 179.9985), (-17, 178)])
        let near = try XCTUnwrap(MapClusterLevel.make(set, step: 14, spacing: spacing))
        XCTAssertEqual(near.clusters.map(\.count), [3, 1])
        let center = near.clusters[0].center
        XCTAssertTrue((0..<1).contains(center.x))
        XCTAssertLessThan(min(center.x, 1 - center.x), 0.0001, "At the line, not on the other side of the world")
        let far = try XCTUnwrap(MapClusterLevel.make(set, step: 40, spacing: spacing))
        XCTAssertEqual(far.clusters.count, 4)
        // Every zoom step, whatever width is left for the last column.
        let places: [(Double, Double)] = (0..<400).map { index in
            let away = Double(index) * 0.004
            return (-17 + Double(index % 7) * 0.3, index % 2 == 0 ? 180 - away : away - 180)
        }
        let dense = self.set(places)
        for step in 0...30 {
            let level = try XCTUnwrap(MapClusterLevel.make(dense, step: step, spacing: spacing))
            XCTAssertEqual(level.clusters.reduce(0) { $0 + $1.count }, 400)
            let distance = spacing / MapClusterLevel.pointsPerWorld(step: step)
            for (index, a) in level.clusters.enumerated() {
                for b in level.clusters[(index + 1)...] {
                    let x = abs(a.center.x - b.center.x), y = abs(a.center.y - b.center.y)
                    XCTAssertGreaterThanOrEqual(max(min(x, 1 - x), y), distance, "Pins touch at step \(step)")
                }
            }
        }
    }

    func testStepsRoundDownAndStayInRange() {
        XCTAssertEqual(MapClusterLevel.step(pointsPerWorld: 0), 0)
        XCTAssertEqual(MapClusterLevel.step(pointsPerWorld: .infinity), 0)
        XCTAssertEqual(MapClusterLevel.step(pointsPerWorld: 1e30), MapClusterLevel.maximumStep)
        for step in 1...MapClusterLevel.maximumStep {
            let scale = MapClusterLevel.pointsPerWorld(step: step)
            XCTAssertEqual(MapClusterLevel.step(pointsPerWorld: scale * 1.0001), step)
            XCTAssertEqual(MapClusterLevel.step(pointsPerWorld: scale * 0.999), step - 1)
        }
    }

    func testEmptyPolarAndCancelledInputs() {
        XCTAssertEqual(MapClusterLevel.make(set([]), step: 5, spacing: spacing)?.clusters.count, 0)
        XCTAssertEqual(MapClusterLevel.make(set([(90, 180), (-90, -180)]), step: 0, spacing: spacing)?.members.count, 2)
        XCTAssertNil(MapClusterLevel.make(set([(1, 1)]), step: 5, spacing: spacing, isCancelled: { true }))
    }

    func testPointSetKeepsDisplayOrderAndCountsTheRest() {
        let items = [MapMedia.item("a", at: (1, 1)), MapMedia.item("b", at: nil), MapMedia.item("c", at: (3, 3)), MapMedia.item("d", at: (4, 4))]
        let set = MapPointSet(items: items, visibleIndices: [2, 1, 0])
        XCTAssertEqual(set.itemIndices, [2, 0])
        XCTAssertEqual(set.withoutLocation, 1)
        XCTAssertEqual(set.point(forItem: 0), 1)
        XCTAssertNil(set.point(forItem: 1))
        XCTAssertNil(set.point(forItem: 3), "Filtered out")
    }
}
