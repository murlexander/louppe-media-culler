import XCTest
@testable import Louppe

/// A wrong place would be written into Photos without a word, so these are the days on which that could happen.
final class PlaceGuessTests: XCTestCase {
    func testOnlyAClearPlaceIsGuessed() throws {
        let copenhagen = Coordinate(latitude: 55.676, longitude: 12.568), aarhus = Coordinate(latitude: 56.157, longitude: 10.211)
        let tokyo = Coordinate(latitude: 35.690, longitude: 139.700), kyoto = Coordinate(latitude: 35.011, longitude: 135.768)
        let home = try XCTUnwrap(TimeZone(identifier: "Europe/Copenhagen")), away = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))
        /// So many hours after 1 June 2026 in UTC.
        func moment(_ hours: Double) -> Date { Date(timeIntervalSince1970: 1_780_272_000 + hours * 3600) }
        /// A photo every half hour.
        func stay(_ place: Coordinate, _ from: Double, _ to: Double) -> [PlaceGuess.Known] { stride(from: from, through: to, by: 0.5).map { .init(date: moment($0), coordinate: place) } }
        /// What is guessed for shots at these hours, by a camera that shows the time of a zone and does not name it.
        func guess(_ known: [PlaceGuess.Known], _ hours: [Double], clock: TimeZone, now: Double = 4800) -> [String: PlaceGuess.Place] {
            PlaceGuess(known: known, names: .bundled, device: home, now: moment(now)).places(for: hours.map {
                .init(id: "\($0)", date: moment($0 + Double(clock.secondsFromGMT(for: moment($0)) - home.secondsFromGMT(for: moment($0))) / 3600), zone: nil)
            })
        }
        // Two weeks at home, a flight, two days in Tokyo from 9 in the morning to 10 at night, and a day in Kyoto.
        let weeks = (-14..<0).flatMap { stay(copenhagen, Double($0) * 24 + 7, Double($0) * 24 + 20) }
        let trip = weeks + stay(copenhagen, 6, 9) + stay(tokyo, 24, 37) + stay(tokyo, 48, 61) + stay(tokyo, 72, 74) + stay(kyoto, 77, 85)
        let days = (0...12).flatMap { [24.25 + Double($0), 48.25 + Double($0)] } + [72.75, 73.25, 78.25, 80.25, 83.25]
        for clock in [home, away] {
            XCTAssertEqual(guess(trip, [8, 73, 78], clock: clock), [:], "too few shots to tell that the clock is \(clock.identifier)")
            let places = guess(trip, days, clock: clock)
            XCTAssertGreaterThan(places.count, 13, clock.identifier)
            for (id, place) in places { XCTAssertLessThan(place.coordinate.distance(to: Double(id)! > 75 ? kyoto : tokyo), 5, "\(id) on \(clock.identifier)") }
        }
        // Photos of a friend who was elsewhere: a few change nothing, and as many as his own leave it open.
        let known = weeks + stay(copenhagen, 7, 20), few = [9.1, 9.2, 13.1].map { PlaceGuess.Known(date: moment($0), coordinate: aarhus) }
        XCTAssertLessThan(try XCTUnwrap(guess(known + few, [9.15], clock: home)["9.15"]).coordinate.distance(to: copenhagen), 1)
        XCTAssertEqual(guess(known + stay(aarhus, 7.1, 20.1), [9.15], clock: home), [:])
        // A clock that began anew shows 1 January of a year that has photos too.
        let january = -151.0 * 24, winter = (0...6).flatMap { stay(copenhagen, january + Double($0) * 24, january + Double($0) * 24 + 23) }
        XCTAssertEqual(guess(winter, [january + 14, january + 38], clock: home, now: 9600), [:])
        XCTAssertEqual(guess(winter, [january + 14, january + 38], clock: home).count, 2, "in the same year it is a real New Year’s Day")
    }
}
