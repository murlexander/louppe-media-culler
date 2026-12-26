import XCTest
@testable import Pocket

@MainActor final class GridTitleTests: XCTestCase {
    private let pair = FileKind(hasRaw: true, still: "JPEG"), jpeg = FileKind(still: "JPEG"), mov = FileKind(video: "MOV")

    /// 215 pairs and 8 videos, as on his card.
    private func title(_ filter: GridFilter = GridFilter(), photos: [FileKind]? = nil, videos: Int = 8, scenes: Int? = nil, grouped: Int? = nil, isListing: Bool = false) -> GridTitle {
        let kinds = (photos ?? Array(repeating: pair, count: 215)) + Array(repeating: mov, count: videos)
        let all = kinds.enumerated().map { index, kind in
            var photo = Photo(id: "\(index)", date: Date(timeIntervalSince1970: Double(index)), isVideo: kind.video != nil)
            photo.files = kind
            return photo
        }
        let counts = Filtered(all, filter, marks: ["0": .yes, "215": .yes], settled: [:]).counts
        return GridTitle(filter: filter, counts: counts, scenes: scenes, grouped: grouped, isListing: isListing)
    }

    func testASingleTypeIsSaid() {
        XCTAssertEqual(title().wordings, ["215 photos, RAW + JPEG, and 8 videos", "215 RAW + JPEG and 8 videos", "215 RAW + JPEG and 8 videos", "215 photos and 8 videos"])
        XCTAssertEqual(title(videos: 0).wordings[0], "215 photos, RAW + JPEG")
        XCTAssertEqual(title(photos: [pair, jpeg]).wordings[0], "2 photos and 8 videos", "two types have a menu")
        XCTAssertEqual(title(scenes: 90).wordings[0], "215 photos, RAW + JPEG, and 8 videos in 90 groups")
    }

    func testAFilterIsNamedWhateverGoesOn() {
        let filter = GridFilter(mark: .unmarked)
        XCTAssertEqual(title(filter).wordings[0], "Unmarked, 221 of 223")
        XCTAssertEqual(title(filter, isListing: true).wordings[0], "Unmarked, 221 of 223, still reading")
        XCTAssertEqual(title(filter, grouped: 40).wordings[0], "Unmarked, 221 of 223, grouping")
        XCTAssertEqual(title(GridFilter(what: .videos, mark: .yes), isListing: true).wordings[0], "Videos marked Yes, 1 of 223, still reading")
        for wording in title(filter, isListing: true).wordings { XCTAssertTrue(wording.hasPrefix("Unmarked, 221") && wording.hasSuffix("still reading"), wording) }
        XCTAssertEqual(title(grouped: 40).wordings, ["Grouping 40 of 223"])
        XCTAssertEqual(title(isListing: true).wordings, ["215 photos and 8 videos so far"])
    }

    func testAFilterLeavesOutTheScenes() {
        XCTAssertEqual(title(GridFilter(what: .videos), scenes: 8).wordings, ["Videos, 8 of 223", "Videos, 8"])
    }

    func testTheLongestThatFitsIsShown() {
        XCTAssertEqual(title().text(width: 1000), title().wordings[0])
        let second = title().wordings[1], room = (second as NSString).size(withAttributes: [.font: UIFont.preferredFont(forTextStyle: .caption1)]).width
        XCTAssertEqual(title().text(width: room + 1), second)
        XCTAssertEqual(title().text(width: 10), "215 photos and 8 videos")
    }
}
