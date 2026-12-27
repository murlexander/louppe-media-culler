import XCTest
@testable import Pocket

@MainActor final class CountsTests: XCTestCase {
    private final class Clock { var day = 0.0; var date: Date { Date(timeIntervalSince1970: 1_800_000_000 + day * 86_400) } }
    private actor Server {
        private(set) var bodies: [[String: String]] = []
        var works = true
        func fail(_ fails: Bool) { works = !fails }
        func take(_ body: [String: String]) -> Bool { bodies.append(body); return works }
        var counts: [String] { bodies.compactMap { $0["event"] } }
    }

    private let clock = Clock(), server = Server()
    private var defaults: UserDefaults!
    private let suite = "CountsTests"

    override func setUp() async throws {
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
    }
    override func tearDown() async throws { defaults.removePersistentDomain(forName: suite) }

    /// A new start of the app.
    private func launch(on day: Double) -> Counts {
        clock.day = day
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return Counts(defaults: defaults, calendar: calendar, now: { [clock] in clock.date }, send: { [server] body, _ in await server.take(body) })
    }

    func testTheQuestionComesOnceAndNotBeforeTheVisitAfterTheFirstMark() {
        let first = launch(on: 0)
        XCTAssertFalse(first.isDue)
        first.happened(.firstMark)
        XCTAssertFalse(first.isDue, "not in the visit in which he sorts for the first time")
        let second = launch(on: 1)
        XCTAssertTrue(second.isDue)
        second.postpone()
        XCTAssertFalse(second.isDue)
        let third = launch(on: 2)
        XCTAssertTrue(third.isDue, "it was not on screen yet")
        third.showed()
        XCTAssertFalse(launch(on: 3).isDue, "closed without an answer")
    }

    func testNoQuestionAfterAnAnswerUnderSupportLouppe() {
        launch(on: 0).happened(.firstMark)
        let counts = launch(on: 1)
        counts.isSharing = false
        XCTAssertFalse(counts.isDue)
        XCTAssertFalse(launch(on: 2).isDue)
    }

    func testNothingIsSentWithoutShare() async {
        let counts = launch(on: 0)
        for count in Count.allCases where count != .optedIn { counts.happened(count) }
        counts.showed()
        XCTAssertNil(counts.sending)
        counts.isSharing = false
        XCTAssertNil(counts.sending)
        XCTAssertNil(launch(on: 1).sending)
        let sent = await server.bodies
        XCTAssertEqual(sent, [])
    }

    func testEachCountIsSentOnceWithNothingButItsWeek() async {
        launch(on: 0).happened(.firstMark)
        launch(on: 8).happened(.firstMark)
        let counts = launch(on: 9)
        counts.isSharing = true
        await counts.sending?.value
        for count in [Count.firstMark, .firstFinish, .firstCamera, .firstFinish] {
            counts.happened(count)
            await counts.sending?.value
        }
        counts.isSharing = false
        counts.isSharing = true
        await counts.sending?.value
        await launch(on: 10).sending?.value
        let sent = await server.bodies
        XCTAssertEqual(sent, [
            ["event": "opted_in", "channel": "ios", "cohort": "2027-W03"],
            ["event": "first_mark", "channel": "ios", "cohort": "2027-W02"],
            ["event": "second_day", "channel": "ios", "cohort": "2027-W02"],
            ["event": "first_finish", "channel": "ios", "cohort": "2027-W03"],
            ["event": "first_camera", "channel": "ios", "cohort": "2027-W03"],
        ])
    }

    /// The request is on its way when he turns it off, and nobody can call it back.
    func testTurnedOffAndOnWhileOneIsSentItGoesOutOnce() async {
        let (gate, open) = AsyncStream.makeStream(of: Void.self), (arrivals, arrive) = AsyncStream.makeStream(of: Void.self)
        let counts = Counts(defaults: defaults, now: { [clock] in clock.date }, send: { [server] body, _ in
            arrive.yield()
            for await _ in gate { break }
            return await server.take(body)
        })
        counts.happened(.firstMark)
        counts.isSharing = true
        for await _ in arrivals { break }
        counts.isSharing = false
        open.yield()
        await counts.sending?.value
        var sent = await server.counts
        XCTAssertEqual(sent, ["opted_in"], "nothing follows after he turned it off")
        XCTAssertEqual(counts.history.finished, [.optedIn])
        open.yield()
        counts.isSharing = true
        await counts.sending?.value
        sent = await server.counts
        XCTAssertEqual(sent, ["opted_in", "first_mark"])
    }

    func testAFailedCountWaitsForTheNextVisit() async {
        await server.fail(true)
        let counts = launch(on: 0)
        counts.isSharing = true
        await counts.sending?.value
        XCTAssertNil(counts.sending)
        await server.fail(false)
        await launch(on: 1).sending?.value
        XCTAssertNil(launch(on: 2).sending)
        let sent = await server.counts
        XCTAssertEqual(sent, ["opted_in", "opted_in"])
    }

    func testASecondDayIsALaterDayWithinThirtyDays() {
        // The clock starts at 08:00 on 15 January 2027.
        for (day, counts) in [(0.6, false), (0.7, true), (30, true), (30.1, false), (-2, false)] {
            defaults.removePersistentDomain(forName: suite)
            launch(on: 0).happened(.firstMark)
            let later = launch(on: day)
            later.happened(.firstMark)
            XCTAssertEqual(later.history.dates[.secondDay] != nil, counts, "after \(day) days")
        }
    }

    func testTheRequestSaysNothingAboutTheDevice() throws {
        let request = CountServer.request(["event": "first_mark", "channel": "ios", "cohort": "2027-W02"])
        XCTAssertEqual(request.url?.absoluteString, "https://louppe-counts.alex-markin.com/v1/count")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertFalse(request.httpShouldHandleCookies)
        XCTAssertEqual(request.allHTTPHeaderFields, ["Content-Type": "application/json", "User-Agent": "Louppe", "Accept-Language": "en"])
        XCTAssertEqual(try JSONDecoder().decode([String: String].self, from: XCTUnwrap(request.httpBody)), ["event": "first_mark", "channel": "ios", "cohort": "2027-W02"])
    }

    func testOnlyAnAnswerOfTheServerEndsATry() {
        XCTAssertEqual([200, 204, 400, 405].map(CountServer.isFinal), [true, true, true, true])
        XCTAssertEqual([302, 403, 404, 429, 500, 503].map(CountServer.isFinal), [false, false, false, false, false, false])
    }
}
