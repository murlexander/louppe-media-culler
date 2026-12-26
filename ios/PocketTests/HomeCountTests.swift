import XCTest
@testable import Pocket

final class HomeCountTests: XCTestCase {
    /// iPhones, the iPad mini upright and on its side, the Duo open, and the largest iPad: no row has a gap.
    func testRolledUpSectionsEndInAFullRow() {
        let expected: [CGFloat: (trips: Int, albums: Int)] = [343: (5, 9), 370: (5, 9), 408: (5, 9), 712: (6, 12), 1101: (6, 9), 1334: (6, 11)]
        for (width, counts) in expected {
            let trips = HomeCount.columns(in: width, atLeast: 320, spacing: 20), albums = HomeCount.columns(in: width, atLeast: 104, spacing: 12)
            XCTAssertEqual(HomeCount.trips(of: 100, columns: trips), counts.trips, "\(width)")
            XCTAssertEqual(HomeCount.albums(of: 100, columns: albums), counts.albums, "\(width)")
        }
        for number in [5, 10] {
            for columns in 1...14 {
                XCTAssertEqual(HomeCount.shown(about: number, of: 100, columns: columns) % columns, 0)
                XCTAssertEqual(HomeCount.shown(about: number, of: 3, columns: columns), min(3, HomeCount.shown(about: number, of: 100, columns: columns)))
            }
        }
        XCTAssertEqual(HomeCount.columns(in: 0, atLeast: 320, spacing: 20), 1, "before the page has a width")
    }
}
