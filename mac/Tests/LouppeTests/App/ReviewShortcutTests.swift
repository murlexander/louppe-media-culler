import AppKit
import XCTest
@testable import Louppe

extension ReviewShortcutPreferences {
    /// Replaces an action's first key, or adds one where it has none.
    mutating func set(_ binding: ReviewShortcutBinding, for action: ReviewShortcutAction) -> Bool {
        if let first = assignments(for: action).first { return replace(first.id, with: binding, for: action, scope: first.scope) }
        return add(binding, for: action, scope: action.defaultScope)
    }
}

@MainActor
final class ReviewShortcutTests: XCTestCase {
    func testSavedLayoutChoiceAndBothAliasMapsSurviveNewPhysicalDefault() {
        let defaults = temporaryDefaults()
        var preferences = ReviewShortcutPreferences(interpretation: .keyboardLayout)
        XCTAssertTrue(preferences.add(.init(character: "b", keyCode: 11), for: .yes, scope: .gallery))
        let layoutAliases = preferences.assignments(for: .yes)
        preferences.interpretation = .physicalPosition
        XCTAssertTrue(preferences.add(.init(character: "v", keyCode: 9), for: .no, scope: .grid))
        let physicalAliases = preferences.assignments(for: .no)
        preferences.interpretation = .keyboardLayout
        preferences.save(to: defaults)

        var loaded = ReviewShortcutPreferences.load(from: defaults)
        XCTAssertEqual(loaded, preferences)
        XCTAssertEqual(loaded.interpretation, .keyboardLayout)
        XCTAssertEqual(loaded.assignments(for: .yes), layoutAliases)
        loaded.interpretation = .physicalPosition
        XCTAssertEqual(loaded.assignments(for: .no), physicalAliases)
    }

    func testPreferencesRoundTripAndInvalidSavedDataFallsBackSafely() {
        let defaults = temporaryDefaults()
        var preferences = ReviewShortcutPreferences()
        XCTAssertTrue(preferences.set(.init(character: "b", keyCode: 11), for: .yes))
        preferences.interpretation = .physicalPosition
        preferences.save(to: defaults)
        XCTAssertEqual(ReviewShortcutPreferences.load(from: defaults), preferences)
        XCTAssertEqual(ReviewShortcutPreferences.decode("broken"), ReviewShortcutPreferences())
        let invalid = #"{"interpretation":"physicalPosition","customBindings":{"yes":{"character":"d","keyCode":17}}}"#
        XCTAssertEqual(ReviewShortcutPreferences.decode(invalid), ReviewShortcutPreferences())
        let reserved = #"{"interpretation":"physicalPosition","customBindings":{"yes":{"character":"b","keyCode":49}}}"#
        XCTAssertEqual(ReviewShortcutPreferences.decode(reserved), ReviewShortcutPreferences())
    }

    func testSavedPBindingFromBeforeFocusPeakingSurvivesInBothModes() throws {
        for mode in ReviewShortcutInterpretation.allCases {
            // A pre-1.15 file: Info on P, no focusPeaking entry in either map.
            let info = #"[{"id":"\#(UUID().uuidString)","binding":{"character":"p","keyCode":35},"scope":"all"}]"#
            let raw = #"{"schemaVersion":2,"interpretation":"\#(mode.rawValue)","layoutBindings":{"info":\#(info)},"physicalBindings":{"info":\#(info)}}"#
            let loaded = try JSONDecoder().decode(ReviewShortcutPreferences.self, from: Data(raw.utf8))
            XCTAssertEqual(loaded.interpretation, mode)
            for interpretation in ReviewShortcutInterpretation.allCases {
                var view = loaded
                view.interpretation = interpretation
                XCTAssertEqual(view.assignments(for: .info).map(\.binding.character), ["p"], "\(mode), \(interpretation)")
                XCTAssertTrue(view.assignments(for: .focusPeaking).isEmpty, "Peaking yields its default key")
                XCTAssertEqual(view.match(for: event(code: 35, character: "p"), context: .galleryPhoto)?.action, .info)
            }
            XCTAssertEqual(ReviewShortcutPreferences.decode(raw), loaded, "The saved configuration is kept, not reset")
            XCTAssertEqual(ReviewShortcutPreferences.decode(loaded.encoded), loaded)
        }
    }

    func testLegacyMigrationKeepsCustomKeyAndInheritedNavigation() {
        let legacy = #"{"interpretation":"keyboardLayout","customBindings":{"next":{"character":"t","keyCode":17},"grid":{"character":"v","keyCode":9}}}"#
        var preferences = ReviewShortcutPreferences.decode(legacy)
        XCTAssertEqual(preferences.interpretation, .keyboardLayout)
        XCTAssertEqual(preferences.hint(for: .next), "T / → / ↓ / Space")
        XCTAssertEqual(preferences.hint(for: .grid), "Tab / V")
        XCTAssertEqual(preferences.match(for: event(code: 49, character: " "), context: .galleryPlayableAudio)?.action, .playPause)
        preferences.interpretation = .physicalPosition
        XCTAssertEqual(preferences.match(for: event(code: 17, character: "y"), context: .gridPhoto)?.action, .next)
        XCTAssertEqual(ReviewShortcutPreferences.decode(preferences.encoded), preferences)
    }

    func testAmbiguousOrInvalidNewSavedMapsFallBackSafely() throws {
        var preferences = ReviewShortcutPreferences(interpretation: .keyboardLayout)
        XCTAssertTrue(preferences.add(.init(character: "b", keyCode: 11), for: .yes))
        let data = try XCTUnwrap(preferences.encoded.data(using: .utf8))
        var root = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var map = try XCTUnwrap(root["layoutBindings"] as? [String: Any])
        let yes = try XCTUnwrap(map["yes"] as? [[String: Any]])
        var duplicate = yes[1]
        duplicate["id"] = UUID().uuidString
        map["no"] = [duplicate]
        root["layoutBindings"] = map
        let ambiguous = String(decoding: try JSONSerialization.data(withJSONObject: root), as: UTF8.self)
        XCTAssertEqual(ReviewShortcutPreferences.decode(ambiguous), ReviewShortcutPreferences())
        root["schemaVersion"] = 999
        XCTAssertEqual(ReviewShortcutPreferences.decode(String(decoding: try JSONSerialization.data(withJSONObject: root), as: UTF8.self)), ReviewShortcutPreferences())
    }

    /// The actions Louppe 1.15 and 1.16 know. Their decoder drops the whole
    /// saved set when either table holds any other key. Never extend this list.
    private static let releasedActions: Set<String> = [
        "yes", "no", "previous", "next", "previousRow", "nextRow", "playPause", "seekBackward", "seekForward",
        "browser", "info", "clipping", "grid", "export", "clear", "undo", "actualSize", "phoneSize",
        "clearStars", "oneStar", "twoStars", "threeStars", "fourStars", "fiveStars",
        "folders", "previousFolder", "nextFolder", "focusPeaking",
    ]

    private func assertReleasedVersionsAccept(_ preferences: ReviewShortcutPreferences, line: UInt = #line) throws {
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(preferences.encoded.utf8)) as? [String: Any], line: line)
        XCTAssertEqual(root["schemaVersion"] as? Int, 2, line: line)
        for table in ["layoutBindings", "physicalBindings"] {
            let keys = Set(try XCTUnwrap(root[table] as? [String: Any], line: line).keys)
            XCTAssertEqual(keys.subtracting(Self.releasedActions), [], table, line: line)
        }
    }

    func testTheMapKeyNeverCostsAReleasedVersionItsShortcuts() throws {
        for mode in ReviewShortcutInterpretation.allCases {
            // The map key itself changed.
            var changed = ReviewShortcutPreferences(interpretation: mode)
            XCTAssertTrue(changed.set(.init(character: "b", keyCode: 11), for: .yes))
            XCTAssertTrue(changed.set(.init(character: "n", keyCode: 45), for: .map))
            try assertReleasedVersionsAccept(changed)
            XCTAssertEqual(ReviewShortcutPreferences.decode(changed.encoded), changed)
            XCTAssertEqual(ReviewShortcutPreferences.decode(changed.encoded).match(for: event(code: 45, character: "n"), context: .gridPhoto)?.action, .map)

            // Another action has used M since before the map existed.
            var taken = ReviewShortcutPreferences(interpretation: mode)
            let map = try XCTUnwrap(taken.assignments(for: .map).first)
            XCTAssertTrue(taken.remove(map.id, for: .map))
            XCTAssertTrue(taken.set(.init(character: "m", keyCode: 46), for: .info))
            try assertReleasedVersionsAccept(taken)
            let read = ReviewShortcutPreferences.decode(taken.encoded)
            XCTAssertEqual(read.match(for: event(code: 46, character: "m"), context: .gridPhoto)?.action, .info)
            XCTAssertEqual(read.assignments(for: .map), [])
            try assertReleasedVersionsAccept(read)
        }
    }

    /// 1.16 saves again without the map's part, and may give its key away.
    func testTheMapKeyYieldsToWhateverAReleasedVersionSaved() throws {
        var preferences = ReviewShortcutPreferences(interpretation: .keyboardLayout)
        XCTAssertTrue(preferences.set(.init(character: "m", keyCode: 46), for: .map))
        XCTAssertTrue(preferences.set(.init(character: "b", keyCode: 11), for: .yes))
        var root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(preferences.encoded.utf8)) as? [String: Any])
        root = root.filter { ["schemaVersion", "interpretation", "layoutBindings", "physicalBindings"].contains($0.key) }
        var table = try XCTUnwrap(root["layoutBindings"] as? [String: Any])
        table["info"] = [["id": UUID().uuidString, "scope": "all", "binding": ["character": "m", "keyCode": 46]] as [String: Any]]
        table["map"] = nil
        root["layoutBindings"] = table
        let read = ReviewShortcutPreferences.decode(String(decoding: try JSONSerialization.data(withJSONObject: root), as: UTF8.self))
        XCTAssertEqual(read.hint(for: .yes), "B", "Nothing else is lost")
        XCTAssertEqual(read.hint(for: .info), "M")
        XCTAssertEqual(read.assignments(for: .map), [])
    }

    private func event(code: UInt16, character: String, modifiers: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                         windowNumber: 0, context: nil, characters: character,
                         charactersIgnoringModifiers: character, isARepeat: false, keyCode: code)!
    }

    func testEstablishedDefaultIDsAndInventoryOrderStayStable() {
        let established = "yes no previous next previousRow nextRow playPause seekBackward seekForward browser info clipping grid export clear undo actualSize phoneSize clearStars oneStar twoStars threeStars fourStars fiveStars".split(separator: " ").map(String.init)
        XCTAssertEqual(Array(ReviewShortcutAction.allCases.prefix(established.count)).map(\.rawValue), established)
        for (position, name) in established.enumerated() {
            let action = ReviewShortcutAction(rawValue: name)!
            for (offset, assignment) in ReviewShortcutPreferences.defaultAssignments(for: action).enumerated() {
                XCTAssertEqual(assignment.id.uuidString.lowercased(), "00000000-0000-0000-0000-" + String(format: "%012x", position * 16 + offset + 1))
            }
        }
        XCTAssertEqual(CommandShortcutAction.allCases.last, .enclosingFolder)
        XCTAssertEqual(CommandShortcutPreferences.defaultBindings(for: .enclosingFolder).first?.display, "⌘↑")
    }

    func testLegacyBindingsOnNewDefaultsSurviveInBothInterpretations() throws {
        for mode in ReviewShortcutInterpretation.allCases {
            let raw = """
            {"interpretation":"\(mode.rawValue)","customBindings":{
              "yes":{"character":"t","keyCode":17},
              "no":{"character":"[","keyCode":33},
              "info":{"character":"]","keyCode":30}}}
            """
            let preferences = try JSONDecoder().decode(ReviewShortcutPreferences.self, from: Data(raw.utf8))
            XCTAssertEqual(preferences.interpretation, mode)
            XCTAssertEqual(preferences.assignments(for: .yes).first?.binding.character, "t")
            XCTAssertEqual(preferences.assignments(for: .no).first?.binding.character, "[")
            XCTAssertEqual(preferences.assignments(for: .info).first?.binding.character, "]")
            for action in newActions { XCTAssertTrue(preferences.assignments(for: action).isEmpty) }
            XCTAssertEqual(ReviewShortcutPreferences.decode(preferences.encoded), preferences)
        }
    }

    func testSchemaTwoMissingDefaultsYieldOnlyInTheAffectedMode() throws {
        var preferences = ReviewShortcutPreferences(interpretation: .keyboardLayout)
        for action in newActions {
            XCTAssertTrue(preferences.remove(preferences.assignments(for: action)[0].id, for: action))
        }
        XCTAssertTrue(preferences.add(.init(character: "t", keyCode: 17), for: .yes))
        XCTAssertTrue(preferences.add(.init(character: "[", keyCode: 33), for: .no))
        XCTAssertTrue(preferences.add(.init(character: "]", keyCode: 30), for: .info))
        let raw = try omittingNewEntries(preferences)
        var loaded = try JSONDecoder().decode(ReviewShortcutPreferences.self, from: raw)
        for action in newActions { XCTAssertTrue(loaded.assignments(for: action).isEmpty) }
        XCTAssertEqual(loaded.assignments(for: .yes), preferences.assignments(for: .yes))
        loaded.interpretation = .physicalPosition
        for action in newActions { XCTAssertEqual(loaded.assignments(for: action), ReviewShortcutPreferences.defaultAssignments(for: action)) }
        XCTAssertEqual(ReviewShortcutPreferences.decode(loaded.encoded), loaded)
    }

    func testMigrationComparesActiveKeyMeaningAndOverlappingContexts() throws {
        for mode in ReviewShortcutInterpretation.allCases {
            var preferences = ReviewShortcutPreferences(interpretation: mode)
            let action = ReviewShortcutAction.folders
            XCTAssertTrue(preferences.remove(preferences.assignments(for: action)[0].id, for: action))
            let binding = mode == .physicalPosition
                ? ReviewShortcutBinding(character: "v", keyCode: 17)
                : ReviewShortcutBinding(character: "t", keyCode: 9)
            XCTAssertTrue(preferences.add(binding, for: .yes, scope: .galleryPhotos))
            let loaded = try JSONDecoder().decode(ReviewShortcutPreferences.self, from: omittingNewEntries(preferences))
            XCTAssertTrue(loaded.assignments(for: .folders).isEmpty)
            XCTAssertEqual(loaded.assignments(for: .yes), preferences.assignments(for: .yes))
        }
    }

    func testMissingCommandDefaultYieldsToSavedArrowAndRoundTrips() throws {
        let raw = #"{"schemaVersion":1,"customBindings":{"export":[{"character":"↑","keyCode":126,"modifiers":"command"}]}}"#
        let preferences = try JSONDecoder().decode(CommandShortcutPreferences.self, from: Data(raw.utf8))
        XCTAssertTrue(preferences.bindings(for: .enclosingFolder).isEmpty)
        XCTAssertEqual(preferences.hint(for: .export), "⌘↑")
        XCTAssertEqual(CommandShortcutPreferences.decode(preferences.encoded), preferences)
        var changed = preferences
        XCTAssertFalse(changed.reset(for: .enclosingFolder))
        let legacy = #"{"schemaVersion":1,"customBindings":{"rescan":[{"character":"t","keyCode":17,"modifiers":"command"}]}}"#
        let loaded = try JSONDecoder().decode(CommandShortcutPreferences.self, from: Data(legacy.utf8))
        XCTAssertEqual(loaded.hint(for: .rescan), "⌘T")
        XCTAssertEqual(loaded.hint(for: .enclosingFolder), "⌘↑")
    }

    private let newActions: [ReviewShortcutAction] = [.folders, .previousFolder, .nextFolder]
    private func omittingNewEntries(_ preferences: ReviewShortcutPreferences) throws -> Data {
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(preferences.encoded.utf8)) as? [String: Any])
        for key in ["layoutBindings", "physicalBindings"] {
            var map = object[key] as! [String: Any]
            for action in newActions { map.removeValue(forKey: action.rawValue) }
            object[key] = map
        }
        return try JSONSerialization.data(withJSONObject: object)
    }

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
