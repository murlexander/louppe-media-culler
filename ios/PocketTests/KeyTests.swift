import XCTest
@testable import Pocket

@MainActor final class KeyTests: XCTestCase {
    /// While a menu, a question or a picker lies over the screen, the keys are its own: Escape closes it and
    /// does not lead back to Home.
    func testTheKeysRestWhileSomethingLiesOverTheScreen() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene), window = UIWindow(windowScene: scene)
        let parent = UIViewController(), child = UIViewController(), view = KeyView()
        parent.addChild(child); parent.view.addSubview(child.view); child.didMove(toParent: parent)
        child.view.addSubview(view)
        window.rootViewController = parent
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        view.keys = [Key("Back to Home", UIKeyCommand.inputEscape, repeats: false) {}]
        XCTAssertEqual(view.keyCommands?.map(\.input), [UIKeyCommand.inputEscape])
        XCTAssertEqual(view.keyCommands?.first?.repeatBehavior, .nonRepeatable)
        let question = UIAlertController(title: "Delete?", message: nil, preferredStyle: .alert)
        parent.present(question, animated: false)
        let isAsked = await waitUntil { parent.presentedViewController === question && !question.isBeingPresented }
        XCTAssertTrue(isAsked)
        XCTAssertNil(view.keyCommands)
        question.dismiss(animated: false)
        let isOver = await waitUntil { parent.presentedViewController == nil }
        XCTAssertTrue(isOver)
        XCTAssertEqual(view.keyCommands?.count, 1)
    }
}
