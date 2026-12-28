#if !APP_STORE
import AppKit
import Combine
import Sparkle
import XCTest
@testable import Louppe

@MainActor
final class CheckForUpdatesTests: XCTestCase {
    private let controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: nil, userDriverDelegate: nil)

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
}
#endif
