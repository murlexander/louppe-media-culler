import UIKit
import XCTest
@testable import Louppe

/// What is worked out the quick way must be what the plain way gives.
@MainActor final class ShortcutTests: XCTestCase {
    func testTheMarksOfACardAreThoseOfEachPhoto() {
        let shots = (0..<12).map { "card:DSCF\($0):2026:12:04 12:33:41.70" }, files = shots.flatMap { [CardPhoto.file(.still, of: $0), CardPhoto.file(.raw, of: $0)] }
        for marksFiles in [false, true] {
            var decisions = Decisions()
            decisions.mark([shots[0], shots[3]], .yes)
            decisions.mark([shots[1]], .no)
            if marksFiles { decisions.mark([files[0], files[9]], .no); decisions.mark([files[14]], .yes) }
            for ids in [shots, files] {
                let marks = decisions.marks(of: Set(ids))
                for id in ids { XCTAssertEqual(marks[id], decisions[id], "\(id), files marked \(marksFiles)") }
            }
        }
        XCTAssertEqual(CardPhoto.kind(of: "a#raw"), .raw)
        XCTAssertEqual(CardPhoto.kind(of: "a#still"), .still)
        for id in ["", "w", "raw", "a#Raw", "still", "A/L0/001", "card:a:video"] { XCTAssertNil(CardPhoto.kind(of: id), id) }
    }
}
