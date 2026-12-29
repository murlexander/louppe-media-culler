import AppKit
import XCTest
@testable import Louppe

@MainActor
final class CommandShortcutTests: XCTestCase {
    func testMalformedSavedMapsCannotActivateReservedOrAmbiguousCommands() throws {
        let defaults = CommandShortcutPreferences()
        let invalid = [
            "", "broken", String(repeating: "x", count: 100_001),
            #"{"schemaVersion":2,"customBindings":{}}"#,
            #"{"schemaVersion":1,"customBindings":{"quit":[]}}"#,
            #"{"schemaVersion":1,"customBindings":{"export":[{"character":"q","keyCode":12,"modifiers":"command"}]}}"#,
            #"{"schemaVersion":1,"customBindings":{"export":[{"character":"t","keyCode":17,"modifiers":"command"},{"character":"t","keyCode":3,"modifiers":"command"}]}}"#,
            #"{"schemaVersion":1,"customBindings":{"export":[{"character":"t","keyCode":17,"modifiers":"command"}],"rescan":[{"character":"t","keyCode":3,"modifiers":"command"}]}}"#,
        ]
        for raw in invalid { XCTAssertEqual(CommandShortcutPreferences.decode(raw), defaults) }
        XCTAssertThrowsError(try JSONDecoder().decode(CommandShortcutPreferences.self, from: Data(invalid[4].utf8)))
    }
}
