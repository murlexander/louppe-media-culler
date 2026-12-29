import XCTest
@testable import Louppe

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

    /// A large album takes minutes, and iOS may end the app before it has all been read.
    func testWhatWasReadIsSavedAlongTheWay() async {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString), analyzer = Analyzer(folder: folder)
        defer { try? FileManager.default.removeItem(at: folder) }
        // Videos on a card need no look inside.
        let photos = (0..<600).map { Photo(id: "card:LEAVE-\($0)", date: Date(timeIntervalSince1970: Double($0)), isVideo: true) }
        actor Reports { var read = 0; func add(_ more: Int) -> Int { read += more; return read } }
        let reports = Reports(), reached = expectation(description: "past the first save"), (gate, open) = AsyncStream.makeStream(of: Void.self)
        let reading = Task {
            await analyzer.read(photos, for: .kinds) { new in
                guard await reports.add(new.count) == 264 else { return }
                reached.fulfill()
                for await _ in gate { break }
            }
        }
        await fulfillment(of: [reached], timeout: 20)
        // The app ends here. The next start has what was saved.
        let known = await Analyzer(folder: folder).known(photos).count
        XCTAssertEqual(known, Analyzer.savedAfter)
        open.yield()
        await reading.value
    }

    /// Changes in Photos that come faster than the library is read must not keep Home waiting for ever.
    func testEveryLookAtTheLibraryCountsAndOneFollows() async {
        let looks = OneAtATime()
        var begun = 0, ended = 0, together = 0
        func look() async {
            begun += 1
            together = max(together, begun - ended)
            try? await Task.sleep(for: .milliseconds(60))
            ended += 1
        }
        let asked = (0..<10).map { number in
            Task {
                try? await Task.sleep(for: .milliseconds(20 * number))
                await looks.run(look)
                return ended
            }
        }
        var last = 0
        for one in asked { last = await one.value }
        XCTAssertEqual(together, 1)
        XCTAssertEqual(last, begun, "nobody goes on before the last look")
        XCTAssertGreaterThan(begun, 1)
        XCTAssertLessThan(begun, 10)
        await looks.run(look)
        XCTAssertEqual(ended, begun)
        XCTAssertEqual(ended, last + 1, "and again later")
    }
}
