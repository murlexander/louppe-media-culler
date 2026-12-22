import AppKit
import XCTest
@testable import Louppe

/// ⌘K → "Show … Only": one media kind or one file type at a time.
@MainActor
final class TypeFilterPaletteTests: XCTestCase {
    private let mixedFolder = ["A.RAF", "B.JPG", "C.jpeg", "D.MOV", "E.WAV", "F.TXT", "G.NEF"]

    func testPaletteListsOnlyWhatTheFolderContains() throws {
        XCTAssertEqual(typeActionTitles(store(mixedFolder)), [
            "Show Photos Only", "Show Videos Only", "Show Audio Only", "Show Text Only",
            "Show JPEG Only", "Show MOV Only", "Show RAW Only", "Show TXT Only", "Show WAV Only",
            "Show All Types",
        ])
        XCTAssertEqual(typeActionTitles(store(["A.RAF", "B.JPG"])),
                       ["Show JPEG Only", "Show RAW Only", "Show All Types"])
        XCTAssertEqual(typeActionTitles(store(["A.JPG", "B.JPG"])), [], "One type leaves nothing to narrow")
        XCTAssertEqual(typeActionTitles(store([])), [])
    }

    func testEachChoiceReplacesTheLastAndKeepsOtherFilters() throws {
        let store = store(mixedFolder)
        store.filter.excludedStarStates = [.stars(.five)]
        for (id, expected) in [
            ("show-type-only-JPEG", ["B.JPG", "C.jpeg"]),
            ("show-videos-only", ["D.MOV"]),
            ("show-type-only-RAW", ["A.RAF", "G.NEF"]),
            ("show-photos-only", ["A.RAF", "B.JPG", "C.jpeg", "G.NEF"]),
            ("show-audio-only", ["E.WAV"]),
            ("show-text-only", ["F.TXT"]),
            ("show-all-types", mixedFolder),
        ] {
            try run(id, in: store)
            XCTAssertEqual(visible(store), expected.sorted(), id)
            XCTAssertEqual(store.filter.excludedStarStates, [.stars(.five)], id)
        }
        let showAll = try action("show-all-types", in: store)
        XCTAssertFalse(showAll.isEnabled)
        XCTAssertEqual(ActionPaletteView(store: store).unavailableReason(for: showAll), "All types are already shown")
    }

    func testGroupedPairIsItsOwnType() throws {
        let store = store(["A.RAF", "B.JPG"])
        store.items.append(item("P.RAF", paired: "P.JPG"))
        store.rebuildDerivedDataForTesting()
        try run("show-type-only-RAW + JPEG", in: store)
        XCTAssertEqual(visible(store), ["P.RAF"])
        try run("show-type-only-JPEG", in: store)
        XCTAssertEqual(visible(store), ["B.JPG"])
    }

    /// Clean Up's RAW and JPEG commands trash files, so Return must land on
    /// the filter for each of these.
    func testSearchPutsTheFilterFirst() {
        let actions = ActionPaletteView(store: store(mixedFolder)).actions
        for (query, id) in [
            ("jpeg only", "show-type-only-JPEG"), ("only jpeg", "show-type-only-JPEG"),
            ("jpg only", "show-type-only-JPEG"), ("raw only", "show-type-only-RAW"),
            ("raf only", "show-type-only-RAW"), ("mov only", "show-type-only-MOV"),
            ("photos only", "show-photos-only"), ("photo only", "show-photos-only"),
            ("images only", "show-photos-only"), ("video only", "show-videos-only"),
            ("audio only", "show-audio-only"), ("text only", "show-text-only"),
            ("all types", "show-all-types"),
        ] {
            XCTAssertEqual(ActionPaletteSearch.results(for: query, in: actions).first?.id, id, query)
        }
    }

    func testCommandsWaitForARunningFileOperation() throws {
        let store = store(mixedFolder)
        XCTAssertTrue(store.exportWillStart(mode: .copy))
        defer { store.finishExport(mode: .copy, movedIDs: [], requiresRecovery: false) }
        let jpeg = try action("show-type-only-JPEG", in: store)
        XCTAssertFalse(jpeg.isEnabled)
        jpeg.perform()
        XCTAssertFalse(store.isFilteringByType)
    }

    // MARK: - Helpers

    private func store(_ names: [String]) -> SessionStore {
        _ = NSApplication.shared
        let store = SessionStore()
        store.items = names.map { item($0) }
        store.phase = .ready
        store.rebuildDerivedDataForTesting()
        return store
    }

    private func item(_ name: String, paired: String? = nil) -> PhotoItem {
        let kind: MediaKind = switch (name as NSString).pathExtension.lowercased() {
        case "mov": .video
        case "wav": .audio
        case "txt": .text
        default: .photo
        }
        return PhotoItem(
            id: name, primaryURL: URL(fileURLWithPath: "/tmp/\(name)"),
            pairedURL: paired.map { URL(fileURLWithPath: "/tmp/\($0)") },
            captureDate: nil, cameraModel: nil, lensModel: nil, mediaKind: kind, fileSize: 1
        )
    }

    private func typeActionTitles(_ store: SessionStore) -> [String] {
        ActionPaletteView(store: store).actions
            .filter { $0.id.hasPrefix("show-") && $0.id.hasSuffix("-only") || $0.id.hasPrefix("show-type-only-") || $0.id == "show-all-types" }
            .map(\.title)
    }

    private func action(_ id: String, in store: SessionStore) throws -> ActionPaletteAction {
        try XCTUnwrap(ActionPaletteView(store: store).actions.first { $0.id == id }, id)
    }

    private func run(_ id: String, in store: SessionStore) throws {
        let action = try action(id, in: store)
        XCTAssertTrue(action.isEnabled, id)
        action.perform()
    }

    private func visible(_ store: SessionStore) -> [String] {
        store.visibleIndices.map { store.items[$0].id }.sorted()
    }
}
