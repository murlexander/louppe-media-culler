import XCTest
@testable import Louppe

/// Production pairing and metadata-sort measurements. Fixture construction,
/// structural preparation and equivalence checks stay outside measured closures.
/// Run using the opt-in speed benchmark harness.
@MainActor
final class LouppeSpeedScanTests: XCTestCase {
    func testPairing() throws {
        try SpeedBenchmark.requireEnabled()
        let report = SpeedReport(suite: "scan-pairing")

        for count in SpeedBenchmark.sizes {
            for paired in [false, true] {
                let urls = pairingFixture(count: count, paired: paired)
                let mode: RawJPEGPairingMode = paired ? .together : .separate
                let expected = FolderScanner.pairFiles(
                    urls, pairingMode: mode, caseSensitiveNames: false
                )
                let expectedSignatures = signatures(expected)
                XCTAssertEqual(
                    expected.reduce(0) { $0 + ($1.paired == nil ? 1 : 2) },
                    count,
                    "No original may disappear from a pairing projection"
                )
                var result: [(primary: URL, paired: URL?)] = []
                let workload = paired ? "raw-jpeg" : "distinct-stems"
                try report.measure(name: "pairing.\(workload).production", count: count) {
                    result = FolderScanner.pairFiles(
                        urls, pairingMode: mode, caseSensitiveNames: false
                    )
                }
                XCTAssertEqual(signatures(result), expectedSignatures)

                // The same projection also runs on the UI actor while preparing
                // pair-component Clean Up. Include its physical lookup capture.
                let items = urls.map { url in
                    PhotoItem(primaryFile: PhotoFile(
                        id: FolderScanner.fileSystemIdentityPath(for: url), url: url,
                        captureDate: nil, cameraModel: nil, lensModel: nil, fileSize: 1
                    ))
                }
                var preparedPairs: [(raw: PhotoFile, jpeg: PhotoFile)] = []
                try report.measure(name: "pairing.\(workload).physical-pair-preparation.production", count: count) {
                    preparedPairs = FolderScanner.rawJPEGPairs(
                        from: items, root: URL(fileURLWithPath: "/private/tmp", isDirectory: true)
                    )
                }
                XCTAssertEqual(preparedPairs.count, paired ? count / 2 : 0)
                XCTAssertEqual(Set(preparedPairs.flatMap { [$0.raw.id, $0.jpeg.id] }).count,
                               paired ? count : 0)
            }
        }
        try report.finish()
    }

    func testFiniteMetadataSort() throws {
        try SpeedBenchmark.requireEnabled()
        let report = SpeedReport(suite: "scan-metadata-sort")
        for count in SpeedBenchmark.sizes {
            // Prepare the structural generation once, as SessionStore does.
            // Metadata edits reuse its validated chronology.
            let items = FolderScanner.sortItems(metadataFixture(count: count))
            XCTAssertEqual(items.count, count)
            XCTAssertTrue(items.contains { $0.captureDate == nil })
            XCTAssertTrue(items.contains { $0.ratingState == .mixed })
            XCTAssertTrue(items.contains { $0.starRatingState == .mixed })
            XCTAssertTrue(items.contains { $0.colorLabelState == .mixed })
            for key in [PhotoSort.Key.decision, .starRating, .colorLabel] {
                for ascending in [true, false] {
                    let sort = PhotoSort(key: key, ascending: ascending)
                    var production = PreparedSessionIndex()
                    production.rebuildItems(items, sort: sort)
                    let expected = items.indices.sorted {
                        sort.areInOrder(items[$0], items[$1])
                    }
                    XCTAssertEqual(production.sortedIndices, expected)
                    XCTAssertEqual(Set(expected).count, count)
                    let direction = ascending ? "ascending" : "descending"
                    let name = "metadata.\(key).\(direction)"
                    try report.measure(name: "\(name).production", count: count) {
                        production.rebuildPreparedSort(items, sort: sort)
                    }
                    XCTAssertEqual(production.sortedIndices, expected)
                }
            }
        }
        try report.finish()
    }

    /// Ratios of two measurements in one run, always on 100,000 photos:
    /// grouping against the same restore ungrouped, and a text search against
    /// a camera filter that keeps the same photos.
    func testGroupingAndSearchStayNearTheirPlainEquivalents() throws {
        try SpeedBenchmark.requireEnabled()
        let report = SpeedReport(suite: "scan-projection-ratios")
        let count = 100_000
        // 400 photos a day from 08:00 local time stay within one capture day.
        let base = try XCTUnwrap(Calendar.current.date(
            bySettingHour: 8, minute: 0, second: 0, of: Date(timeIntervalSince1970: 1_700_000_000)))
        // No shared prefix: a token that half matches every folder costs more.
        let trips = ["alpha", "bravo", "charlie", "delta", "echo", "foxtrot",
                     "golf", "hotel", "india", "juliett", "kilo", "lima"]
        func items(dated: Bool) -> [PhotoItem] {
            (0..<count).map { offset in
                let id = String(format: "%@/DSC_%06d.%@", trips[offset % 12], offset, offset % 2 == 0 ? "RAF" : "JPG")
                return PhotoItem(primaryFile: PhotoFile(
                    id: id, url: URL(fileURLWithPath: "/private/tmp/LouppeSpeed/\(id)"),
                    captureDate: dated
                        ? base.addingTimeInterval(Double(offset / 400) * 86_400 + Double(offset % 400) * 30) : nil,
                    cameraModel: "Camera \(offset % 12)", lensModel: nil, fileSize: 1))
            }
        }
        var oneCamera = PhotoFilter()
        oneCamera.excludedCameras = Set((0..<12).filter { $0 != 1 }.map { "Camera \($0)" })

        let dated = items(dated: true)
        for (key, groups, limit) in [(PhotoSort.Key.captureDate, count / 400, 6.0), (.camera, 12, 5.0), (.fileType, 2, 5.0)] {
            let sort = PhotoSort(key: key, ascending: true)
            var index = PreparedSessionIndex()
            index.rebuildItems(dated, sort: sort)
            func restore(grouped: Bool) throws -> Double {
                func apply(_ filter: PhotoFilter) {
                    index.applyFilter(filter, to: dated, sort: sort, isGroupingEnabled: grouped)
                }
                try report.measure(name: "restore.\(key).\(grouped ? "grouped" : "ungrouped")", count: count,
                                   prepare: { apply(oneCamera) }) { apply(PhotoFilter()) }
                return try XCTUnwrap(report.rows.last).medianMS
            }
            let grouped = try restore(grouped: true)
            XCTAssertEqual(index.visibleGroups.count, groups)
            XCTAssertEqual(index.visibleLocations.count, count)
            XCTAssertLessThan(grouped / (try restore(grouped: false)), limit, "\(key)")
        }

        let undated = items(dated: false)
        var search = PhotoFilter()
        search.searchText = "dsc bravo"
        var index = PreparedSessionIndex()
        index.rebuildItems(undated, sort: PhotoSort())
        func keepOneTrip(_ filter: PhotoFilter, name: String) throws -> Double {
            func apply(_ filter: PhotoFilter) {
                index.applyFilter(filter, to: undated, sort: PhotoSort(), isGroupingEnabled: true)
            }
            try report.measure(name: name, count: count, prepare: { apply(PhotoFilter()) }) { apply(filter) }
            XCTAssertEqual(index.visibleIndices, undated.indices.filter { $0 % 12 == 1 })
            return try XCTUnwrap(report.rows.last).medianMS
        }
        let camera = try keepOneTrip(oneCamera, name: "filter.camera")
        XCTAssertLessThan(try keepOneTrip(search, name: "filter.ascii-search") / camera, 3.5)
        try report.finish()
    }

    private struct PairSignature: Equatable {
        let primary: String
        let paired: String?
    }

    private func signatures(_ pairs: [(primary: URL, paired: URL?)]) -> [PairSignature] {
        pairs.map {
            PairSignature(
                primary: FolderScanner.fileSystemIdentityPath(for: $0.primary),
                paired: $0.paired.map(FolderScanner.fileSystemIdentityPath(for:))
            )
        }
    }

    private func pairingFixture(count: Int, paired: Bool) -> [URL] {
        let urls = (0..<count).map { index in
            let stem = paired ? index / 2 : index
            let ext = paired && index.isMultiple(of: 2) ? "NEF" : "JPG"
            return URL(fileURLWithPath: String(format:
                "/private/tmp/louppe-speed-urls/folder-%02d/IMG_%06d.%@", stem % 25, stem, ext
            ))
        }
        return shuffled(urls, seed: 79_843)
    }

    private func metadataFixture(count: Int) -> [PhotoItem] {
        let equalNames = ["IMG_2", "IMG_10", "caf\u{00e9}", "cafe\u{0301}", "Same", "same"]
        return (0..<count).map { index in
            let filename = equalNames[index % equalNames.count] + ".JPG"
            let url = URL(fileURLWithPath: "/private/tmp/louppe-speed-metadata/folder-\(index)/\(filename)")
            let date = index.isMultiple(of: 7) ? nil : Date(timeIntervalSince1970: 1_700_000_000 + Double(index % 31))
            let rating: Rating = index % 3 == 0 ? .yes : (index % 3 == 1 ? .no : .undecided)
            let stars = index.isMultiple(of: 6) ? nil : StarRating.allCases[index % 5]
            let color = index.isMultiple(of: 6) ? nil : PhotoColorLabel.allCases[index % 5]
            let primary = PhotoFile(
                id: url.path(percentEncoded: true), url: url,
                captureDate: date, cameraModel: nil, lensModel: nil, fileSize: 1,
                rating: rating, starRating: stars, colorLabel: color
            )
            var partner: PhotoFile?
            if index.isMultiple(of: 4) {
                let partnerURL = url.deletingPathExtension().appendingPathExtension("RAF")
                let mixed = index.isMultiple(of: 8)
                partner = PhotoFile(
                    id: partnerURL.path(percentEncoded: true), url: partnerURL,
                    captureDate: date, cameraModel: nil, lensModel: nil, fileSize: 1,
                    rating: mixed ? (rating == .yes ? .no : .yes) : rating,
                    starRating: mixed ? (stars == .one ? .five : .one) : stars,
                    colorLabel: mixed ? (color == .red ? .purple : .red) : color
                )
            }
            return PhotoItem(primaryFile: primary, pairedFile: partner)
        }
    }

    private func shuffled<T>(_ input: [T], seed: UInt64) -> [T] {
        var result = input
        guard result.count > 1 else { return result }
        var state = seed
        for index in stride(from: result.count - 1, through: 1, by: -1) {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            result.swapAt(index, Int(state % UInt64(index + 1)))
        }
        return result
    }
}
