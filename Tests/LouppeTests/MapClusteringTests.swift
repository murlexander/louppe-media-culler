import Foundation
import XCTest
@testable import Louppe

final class MapClusteringTests: XCTestCase {
    private let spacing = 60.0

    private func set(_ places: [(Double, Double)]) -> MapPointSet {
        MapPointSet(points: places.map { WorldPoint(PhotoGPSCoordinate(latitude: $0.0, longitude: $0.1)) },
                    itemIndices: Array(places.indices))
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
}
