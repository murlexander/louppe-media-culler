import UIKit
import XCTest
@testable import Pocket

/// What is worked out the quick way must be what the plain way gives.
@MainActor final class ShortcutTests: XCTestCase {
    func testPhotosOfAFewDaysAreCutOutOfAllOfThem() {
        let start = Date(timeIntervalSince1970: 1_767_225_600)
        // Several at one moment, and gaps.
        let all = (0..<300).map { index -> Photo in
            let group = index / 3, minutes = group * (group % 7) * 10
            return Photo(id: "\(index)", date: start + TimeInterval(minutes * 60))
        }.sorted { $0.date < $1.date }
        var moments: [Date] = Array(Set(all.map { $0.date }))
        moments.append(start - 5)
        moments.append(start + 301)
        moments.append(all[299].date + 5)
        for from in moments {
            for to in moments where from <= to {
                XCTAssertEqual(PocketModel.photos(all, from: from, through: to), all.filter { $0.date >= from && $0.date <= to })
                XCTAssertEqual(PocketModel.photos(all, from: from, through: to, isHalfOpen: true), all.filter { $0.date >= from && $0.date < to })
            }
        }
        XCTAssertEqual(PocketModel.photos([], from: start, through: start), [])
    }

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

    /// A day that began in winter time and ended in summer time is one day.
    func testTripsKeepTheDaysOfTheCalendar() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Copenhagen")!
        let start = calendar.date(from: DateComponents(year: 2026, month: 3, day: 28))!
        // Twenty photos a day for three days, up to the last minute of each.
        let photos = (0..<3).flatMap { day -> [Photo] in
            let first = calendar.date(byAdding: .day, value: day, to: start)!, next = calendar.date(byAdding: .day, value: 1, to: first)!
            let step = (next.timeIntervalSince(first) - 60) / 19
            return (0..<20).map { Photo(id: "\(day)-\($0)", date: first + step * Double($0)) }
        }
        let trips = TripFinder(calendar: calendar).trips(in: photos)
        XCTAssertEqual(trips.map(\.photos.count), [60])
        XCTAssertEqual(trips.first?.photos, photos)
    }

    /// Only the tile whose mark changed is drawn again, and words come when they are asked for.
    func testATileShowsWhatItIsToldAndSaysIt() {
        let cell = GridCell(frame: CGRect(x: 0, y: 0, width: 98, height: 98))
        let stack = Stack(photos: [Photo(id: "card:FACE", date: Date(timeIntervalSince1970: 1_767_225_600))])
        var decisions = Decisions()
        func show() { cell.show(stack, decisions: decisions, size: .tile(1), isFocused: false); cell.layoutIfNeeded() }
        show()
        XCTAssertEqual(cell.accessibilityValue, "Unmarked")
        XCTAssertEqual(cell.accessibilityCustomActions?.map(\.name), ["Mark Yes", "Mark No"])
        decisions.mark([stack.id], .yes)
        show()
        XCTAssertEqual(cell.accessibilityValue, "Yes")
        XCTAssertTrue(cell.accessibilityLabel?.hasPrefix("Photo, ") == true)
        cell.setNeedsLayout(); cell.layoutIfNeeded()
        show()
        XCTAssertFalse(cell.layer.needsLayout(), "the same again draws nothing")
        cell.prepareForReuse()
        XCTAssertNil(cell.accessibilityLabel)
        show()
        XCTAssertEqual(cell.accessibilityValue, "Yes", "a tile that is used again is filled in anew")
    }
}
