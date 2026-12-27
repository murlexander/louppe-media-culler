import StoreKitTest
import XCTest
@testable import Pocket

@MainActor final class SupportTests: XCTestCase {
    private final class Clock { var day = 0.0; var date: Date { Date(timeIntervalSince1970: 1_800_000_000 + day * 86_400) } }

    private let clock = Clock()
    private var defaults: UserDefaults!
    private let suite = "SupportTests"

    override func setUp() async throws {
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
    }
    override func tearDown() async throws { defaults.removePersistentDomain(forName: suite) }

    /// A new start of the app.
    private func launch(on day: Double) -> Support {
        clock.day = day
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return Support(defaults: defaults, calendar: calendar, now: { [clock] in clock.date })
    }

    /// He starts the app on these days only to sort, and closes what comes up.
    private func letters(sortingOn days: [Double]) -> [Double] {
        days.filter { day in
            let support = launch(on: day), isDue = support.due != nil
            if isDue { support.showed() }
            support.sorted()
            return isDue
        }
    }

    func testSomeoneWhoSortsEveryWeekGetsALetterEverySixWeeks() {
        XCTAssertEqual(letters(sortingOn: stride(from: 0, through: 200, by: 7).map { $0 }), [35, 77, 119, 161])
    }

    func testNobodyIsAskedInTheFirstTwoWeeksOrAfterAFewTries() {
        XCTAssertEqual(letters(sortingOn: (0...13).map(Double.init)), [])
        defaults.removePersistentDomain(forName: suite)
        XCTAssertEqual(letters(sortingOn: [0, 1, 2, 3, 400]), [])
    }

    func testTheFirstLetterIsDifferentFromTheNext() {
        for day in 0..<5 { launch(on: Double(day)).sorted() }
        let first = launch(on: 14)
        XCTAssertEqual(first.due, .first)
        first.showed()
        for day in 15..<20 { launch(on: Double(day)).sorted() }
        XCTAssertNil(launch(on: 55).due)
        XCTAssertEqual(launch(on: 56).due, .again)
    }

    func testAMarkNeverBringsTheLetterUpInTheSameVisit() {
        for day in [0.0, 7, 14, 21] { launch(on: day).sorted() }
        let support = launch(on: 28)
        support.sorted()
        XCTAssertNil(support.due)
        support.wentAway(); clock.day += 0.02; support.cameBack()
        XCTAssertNil(support.due, "half an hour in another app")
        support.wentAway(); clock.day += 0.05; support.cameBack()
        XCTAssertEqual(support.due, .first, "a new visit without a new start")
        support.postpone()
        XCTAssertNil(support.due)
        XCTAssertEqual(launch(on: 29).due, .first, "the next visit")
    }

    func testATipOrDontAskAgainEndsIt() {
        for day in [0.0, 7, 14, 21, 28] { launch(on: day).sorted() }
        let support = launch(on: 30)
        XCTAssertNotNil(support.due)
        support.end()
        XCTAssertNil(support.due)
        XCTAssertNil(launch(on: 4_000).due)
    }

    func testOnlyAYesOrNoCountsAsSorting() {
        let model = PocketModel(file: DecisionFile(url: .temporaryDirectory.appending(path: UUID().uuidString)))
        var marks = 0
        model.gaveMark = { marks += 1 }
        model.change { $0.mark(["a"], .yes) }
        model.change { $0.mark(["b"], .no) }
        XCTAssertEqual(marks, 2)
        model.change { $0.mark(["b"], .no) }
        model.change { $0.mark(["b"], nil) }
        _ = model.undo(in: ["a", "b"])
        _ = model.undo(in: ["a", "b"])
        XCTAssertEqual(marks, 2, "nothing new, cleared and taken back")
    }

    /// Apple may never answer. Then he can ask again, and an answer that comes late still counts.
    func testAShopThatDoesNotAnswer() async {
        final class Silent: TipShop {
            var waiting: [CheckedContinuation<[Tip], any Error>] = []
            func tips() async throws -> [Tip] { try await withCheckedThrowingContinuation { waiting.append($0) } }
            func buy(_ id: String) async throws -> TipResult { .cancelled }
            func listen(_ receive: @escaping @MainActor () -> Void) {}
            func hasTipped() async -> Bool { false }
        }
        let shop = Silent(), tips = Tips(shop: shop, patience: .milliseconds(100)) {}
        Task { await tips.load() }
        let unavailable = Tips.Offer.failed(TipProblem.unavailable.localizedDescription)
        let isSaid = await waitUntil { tips.offer == unavailable }
        XCTAssertTrue(isSaid)
        Task { await tips.load() }
        let asksAgain = await waitUntil { shop.waiting.count == 2 }
        XCTAssertTrue(asksAgain)
        XCTAssertEqual(tips.offer, .loading)
        let tip = Tip(id: Tip.ids[0], name: "Small", price: "$1")
        shop.waiting[0].resume(returning: [tip])
        let isThere = await waitUntil { tips.offer == .ready([tip]) }
        XCTAssertTrue(isThere)
        shop.waiting[1].resume(returning: [tip])
    }

    /// A parent who declines is never reported, so the buttons come back once the page is closed.
    func testATipThatWaitsDoesNotBlockTheNextOne() async {
        final class Asking: TipShop {
            var receive: (@MainActor () -> Void)?, asked = 0
            func tips() async throws -> [Tip] { [] }
            func buy(_ id: String) async throws -> TipResult { asked += 1; return .pending }
            func listen(_ receive: @escaping @MainActor () -> Void) { self.receive = receive }
            func hasTipped() async -> Bool { false }
        }
        var tipped = 0
        let shop = Asking(), tips = Tips(shop: shop) { tipped += 1 }, tip = Tip(id: Tip.ids[0], name: "Small", price: "$1")
        await tips.buy(tip)
        await tips.buy(tip)
        XCTAssertEqual(tips.purchase, .pending)
        XCTAssertEqual(shop.asked, 1, "not twice while he reads that it waits")
        tips.closed()
        XCTAssertEqual(tips.purchase, .none)
        XCTAssertEqual(tipped, 0)
        shop.receive?()
        XCTAssertEqual(tips.purchase, .completed)
        XCTAssertEqual(tipped, 1, "approved after the page was closed")
    }

    // MARK: Tips, with Apple's test shop

    private func session() throws -> SKTestSession {
        guard #available(iOS 27, *) else { throw XCTSkip("The iOS 26.4 simulator answers notEntitled to every test shop") }
        let session = try SKTestSession(configurationFileNamed: "Tips")
        session.resetToDefaultState()
        session.clearTransactions()
        session.disableDialogs = true
        return session
    }

    func testATipIsBoughtFinishedAndRemembered() async throws {
        let session = try session()
        defer { session.clearTransactions() }
        var tipped = 0
        let tips = Tips { tipped += 1 }
        await tips.load()
        guard case .ready(let offered) = tips.offer else { return XCTFail("\(tips.offer)") }
        XCTAssertEqual(offered.map(\.id), Tip.ids, "smallest first")
        await tips.buy(offered[0])
        XCTAssertEqual(tips.purchase, .completed)
        XCTAssertGreaterThanOrEqual(tipped, 1)
        tips.closed()
        XCTAssertEqual(tips.purchase, .none)
        let remembers = await AppleShop().hasTipped()
        XCTAssertTrue(remembers, "a finished tip stays in the history")
    }

    func testAFailedTipSaysSoAndAsksAgain() async throws {
        let session = try session()
        defer { session.clearTransactions() }
        var tipped = false
        let tips = Tips { tipped = true }
        await tips.load()
        guard case .ready(let offered) = tips.offer else { return XCTFail("\(tips.offer)") }
        try await session.setSimulatedError(.generic(.networkError(URLError(.notConnectedToInternet))), forAPI: .purchase)
        await tips.buy(offered[0])
        guard case .failed = tips.purchase else { return XCTFail("\(tips.purchase)") }
        XCTAssertFalse(tipped)
        try await session.setSimulatedError(nil, forAPI: .purchase)
        await tips.buy(offered[0])
        XCTAssertEqual(tips.purchase, .completed)
    }
}
