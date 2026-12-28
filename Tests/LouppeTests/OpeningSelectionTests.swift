import AppKit
import SwiftUI
import XCTest
@testable import Louppe

/// Compares the public entry points used by Opening and Ready thumbnail controls.
/// Fixtures have no access to personal preferences, saved sessions or media.
@MainActor
final class OpeningSelectionTests: XCTestCase {
    func testInitialShiftIncludesImplicitCurrentAndKeepsItAsAnchor() throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let ready = try fixture.readyStore(count: 8)
        defer { ready.beginTerminationPreparation() }
        for initial in [0, 3] {
            ready.setIndex(initial)
            let opening = makeOpening(ready, initial: initial)
            click(6, modifiers: .shift, opening: opening, ready: ready)
            assertState(opening, ready, current: initial, selected: Set(initial...6))
            click(1, modifiers: .shift, opening: opening, ready: ready)
            assertState(opening, ready, current: initial, selected: Set(min(initial, 1)...max(initial, 1)))
        }
    }

    func testInitialCommandIncludesImplicitCurrentAndCannotToggleAwayLastItem() throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let ready = try fixture.readyStore(count: 8)
        defer { ready.beginTerminationPreparation() }
        for initial in [0, 3] {
            ready.setIndex(initial)
            let opening = makeOpening(ready, initial: initial)
            click(initial, modifiers: .command, opening: opening, ready: ready)
            assertState(opening, ready, current: initial, selected: [])
            click(6, modifiers: .command, opening: opening, ready: ready)
            assertState(opening, ready, current: initial, selected: [initial, 6])
        }
    }

    func testNonzeroPairedPhysicalStartHandsOffBothFilesAndCurrent() throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let ready = try fixture.readyStore(count: 8)
        defer { ready.beginTerminationPreparation() }
        let jpeg = ready.items[3].primaryURL
        let raw = fixture.root.appendingPathComponent("PHOTO_003.RAF")
        try FileManager.default.copyItem(at: jpeg, to: raw)
        ready.items[3] = PhotoItem(id: raw.lastPathComponent, primaryURL: raw, pairedURL: jpeg,
            captureDate: nil, cameraModel: nil, lensModel: nil, fileSize: 1)
        ready.rebuildDerivedDataForTesting()
        ready.setIndex(3)
        let opening = OpeningSessionState(snapshot: .init(items: ready.items), viewMode: .grid,
            sourceAccess: nil, initialPhysicalFileID: jpeg.lastPathComponent)
        XCTAssertEqual(opening.currentIndex, 3)
        XCTAssertNil(opening.handoff().currentPhysicalFileID, "Automatic positioning is not user intent")
        click(6, modifiers: .command, opening: opening, ready: ready)
        assertState(opening, ready, current: 3, selected: [3, 6])
        let handoff = opening.handoff(validatedItems: ready.items)
        XCTAssertEqual(handoff.currentPhysicalFileID, raw.lastPathComponent)
        XCTAssertEqual(handoff.selectedPhysicalFileIDs, [raw.lastPathComponent, jpeg.lastPathComponent, "PHOTO_006.JPG"])
        XCTAssertEqual(opening.items.map(\.contentRevision), ready.items.map(\.contentRevision))
        XCTAssertTrue(ready.items.allSatisfy { $0.rating == .undecided })
    }

    private func makeOpening(_ ready: SessionStore, initial: Int) -> OpeningSessionState {
        OpeningSessionState(snapshot: .init(items: ready.items), viewMode: .grid, sourceAccess: nil,
                            initialPhysicalFileID: ready.items[initial].primaryFile.id)
    }

    private func click(_ index: Int, modifiers: NSEvent.ModifierFlags,
                       opening: OpeningSessionState, ready: SessionStore) {
        opening.select(ready.items[index].id, extending: modifiers.contains(.shift), toggling: modifiers.contains(.command))
        ready.handleThumbnailClick(at: index, modifiers: modifiers) { ready.setIndex(index) }
    }

    private func assertState(_ opening: OpeningSessionState, _ ready: SessionStore,
                             current: Int, selected: Set<Int>, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(ready.currentIndex, current, file: file, line: line)
        XCTAssertEqual(ready.selectedIndices, selected, file: file, line: line)
        XCTAssertEqual(opening.currentItem?.id, ready.currentItem?.id, file: file, line: line)
        XCTAssertEqual(opening.selectedIDs, Set(selected.map { ready.items[$0].id }), file: file, line: line)
        let effective = opening.selectedIDs.isEmpty ? Set([opening.currentItem!.id]) : opening.selectedIDs
        XCTAssertEqual(effective, Set(ready.effectiveSelection.map { ready.items[$0].id }), file: file, line: line)
        let handoff = opening.handoff()
        XCTAssertEqual(handoff.currentPhysicalFileID, ready.currentItem?.primaryFile.id, file: file, line: line)
        XCTAssertEqual(handoff.selectedPhysicalFileIDs,
            Set(selected.flatMap { ready.items[$0].individualFiles.map(\.id) }), file: file, line: line)
    }
}
