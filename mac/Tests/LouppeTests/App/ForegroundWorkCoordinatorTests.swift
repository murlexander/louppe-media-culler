import Foundation
import XCTest
@testable import Louppe

@MainActor
final class ForegroundWorkCoordinatorTests: XCTestCase {
    func testSustainedInteractionAndForegroundDemandCannotStarveBackground() async throws {
        let coordinator = ForegroundWorkCoordinator(quietInterval: .seconds(10), maximumDeferral: .milliseconds(80))
        let demand = coordinator.beginForegroundDemand()
        defer { demand.finish() }
        let pulse = Task {
            while !Task.isCancelled {
                coordinator.noteInteraction()
                try? await Task.sleep(for: .milliseconds(5))
            }
        }
        defer { pulse.cancel() }
        let admitted = await coordinator.waitForBackgroundAdmission()
        XCTAssertTrue(admitted, "the per-admission deadline must survive ongoing interaction")
        XCTAssertEqual(coordinator.foregroundDemandCountForTesting, 1)
        XCTAssertEqual(coordinator.waitingCountForTesting, 0)
    }

    private func boundary(_ condition: () -> Bool) async throws {
        try await waitUntil("the expected admission", timeout: .seconds(2)) { condition() }
    }
}

