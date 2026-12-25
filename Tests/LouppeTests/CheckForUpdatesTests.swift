#if !APP_STORE
import AppKit
import Combine
import Sparkle
import XCTest
@testable import Louppe

@MainActor
final class CheckForUpdatesTests: XCTestCase {
    private let controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: nil, userDriverDelegate: nil)

    func testTheFirstValueIsRightAtOnce() {
        for value in [true, false] {
            let model = CheckForUpdatesViewModel(updater: controller.updater, canCheckForUpdates: value,
                                                 changes: Empty<Bool, Never>(completeImmediately: false))
            XCTAssertEqual(model.canCheckForUpdates, value)
        }
        let updater = controller.updater
        XCTAssertEqual(CheckForUpdatesViewModel(updater: updater).canCheckForUpdates, updater.canCheckForUpdates)
    }

    func testAChangeArrivesWhileAMenuIsOpen() {
        // AppKit makes event tracking one of the common modes once there is an application.
        _ = NSApplication.shared
        let changes = PassthroughSubject<Bool, Never>()
        let model = CheckForUpdatesViewModel(updater: controller.updater, canCheckForUpdates: false, changes: changes)
        for value in [true, false] {
            changes.send(value)
            // Only the mode AppKit runs the main loop in while a menu tracks.
            let deadline = Date(timeIntervalSinceNow: 2)
            while model.canCheckForUpdates != value, Date() < deadline {
                RunLoop.main.run(mode: .eventTracking, before: Date(timeIntervalSinceNow: 0.05))
            }
            XCTAssertEqual(model.canCheckForUpdates, value)
        }
    }

    /// A change that Sparkle announces reaches the model.
    func testTheModelFollowsTheUpdater() {
        let updater = controller.updater, model = CheckForUpdatesViewModel(updater: updater)
        var published = 0
        let counting = model.$canCheckForUpdates.dropFirst().sink { _ in published += 1 }
        defer { counting.cancel() }
        updater.willChangeValue(for: \.canCheckForUpdates)
        updater.didChangeValue(for: \.canCheckForUpdates)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
        XCTAssertEqual(published, 1)
        XCTAssertEqual(model.canCheckForUpdates, updater.canCheckForUpdates)
    }
}
#endif
