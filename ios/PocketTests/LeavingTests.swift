import XCTest
@testable import Pocket

/// From the moment he begins to leave the app, nothing that can wait asks Photos.
@MainActor final class LeavingTests: XCTestCase {
    private func leave() { NotificationCenter.default.post(name: UIApplication.willResignActiveNotification, object: nil) }
    private func comeBack() { NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil) }

    override func setUp() async throws { _ = Foreground.shared; comeBack() }
    override func tearDown() async throws { comeBack() }

    func testTheCloudIsAskedAboutOnlyWhileTheAppIsInUse() async throws {
        let state = CloudState(), all = expectation(description: "answers")
        all.expectedFulfillmentCount = 5
        var answers = 0
        leave()
        for number in 0..<5 { state.check("nowhere \(number)") { _ in answers += 1; all.fulfill() } }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(answers, 0)
        comeBack()
        await fulfillment(of: [all], timeout: 5)
        XCTAssertEqual(answers, 5)
    }

    func testPicturesAreReadOnlyWhileTheAppIsInUse() async throws {
        actor Reports { var count = 0; func add() { count += 1 } }
        let reports = Reports(), analyzer = Analyzer(folder: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
        let photos = (0..<30).map { Photo(id: "nowhere \($0)", date: Date(timeIntervalSince1970: Double($0))) }
        leave()
        let reading = Task { await analyzer.read(photos, for: .kinds) { _ in await reports.add() } }
        try await Task.sleep(for: .milliseconds(200))
        var count = await reports.count
        XCTAssertEqual(count, 0)
        comeBack()
        await reading.value
        count = await reports.count
        XCTAssertEqual(count, 2)
    }
}
