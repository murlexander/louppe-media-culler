import AppKit
import SwiftUI
import XCTest
@testable import Louppe

/// Mounted production Grid, native badge events and the session's arrow route.
/// All windows remain offscreen and all stores use disposable settings/storage.
@MainActor
final class GridPointerFollowTests: XCTestCase {
    func testFilteredPointerRatingCannotConsumeNextKeyboardFollow() async throws {
        for direction in [LayoutDirection.leftToRight, .rightToLeft] {
            for scheme in [ColorScheme.light, .dark] {
                let fixture = try SelectionInteractionFixture()
                defer { fixture.remove() }
                let store = try fixture.readyStore(count: 100)
                store.sort = PhotoSort(key: .name, ascending: false)
                store.filter.excludedDecisionStates = [.yes]
                store.setIndex(99)
                store.showBrowser = false
                store.showMetadataPanel = true
                let host = NSHostingView(rootView: SessionView(store: store)
                    .environment(\.accessibilityEnabled, true)
                    .environment(\.layoutDirection, direction).preferredColorScheme(scheme))
                let window = SelectionInteractionFixture.mount(host, size: CGSize(width: 1000, height: 560))
                defer { store.beginTerminationPreparation(); window.contentView = nil; window.close() }
                try await SelectionInteractionFixture.settle(host)
                let scroll = try XCTUnwrap(SelectionInteractionFixture.descendants(host).compactMap { $0 as? ReviewCollectionScrollView }.first)
                scroll.contentView.scroll(to: CGPoint(x: 0, y: scroll.documentView!.bounds.height - scroll.contentView.bounds.height))
                scroll.reflectScrolledClipView(scroll.contentView)
                try await SelectionInteractionFixture.settle(host)
                let bottomY = scroll.contentView.bounds.minY
                XCTAssertGreaterThan(bottomY, 1000)
                try SelectionInteractionFixture.clickControl(L10n.text("Change decision for \(store.items[0].displayName)"), in: host, window: window)
                try await SelectionInteractionFixture.settle(host)
                XCTAssertEqual(store.items[0].rating, .yes, "The mounted badge must receive the native click")
                XCTAssertEqual(store.currentIndex, 99, "Filtering returns to the original first item")
                XCTAssertGreaterThan(scroll.contentView.bounds.minY, 1000, "Pointer rating preserves manual browsing")
                try navigateRight(store)
                try await SelectionInteractionFixture.settle(host)
                XCTAssertEqual(store.currentIndex, 98)
                try fixture.capture(host, name: "grid-\(direction)-\(scheme)")
                try SelectionInteractionFixture.assertCurrentVisible(store, in: scroll)
                XCTAssertEqual(scroll.contentView.bounds.minX, 0)
                store.undo()
                try await SelectionInteractionFixture.settle(host)
                XCTAssertEqual(store.items[0].rating, .undecided)
                XCTAssertEqual(store.visibleIndices.count, 100, "Undo restores the filtered item")
                XCTAssertEqual(store.currentIndex, 0, "Undo restores the rated physical item as current")
                try SelectionInteractionFixture.assertCurrentVisible(store, in: scroll)
            }
        }
    }

    func testReturningFromEmptyGridCannotSuppressKeyboardFollow() async throws {
        let fixture = try SelectionInteractionFixture()
        defer { fixture.remove() }
        let store = try fixture.readyStore(count: 100)
        store.sort = PhotoSort(key: .name, ascending: false)
        store.filter.excludedDecisionStates = [.yes]
        store.setIndex(99)
        let host = NSHostingView(rootView: GridView(store: store).environment(\.accessibilityEnabled, true))
        let window = SelectionInteractionFixture.mount(host, size: CGSize(width: 700, height: 560))
        defer { store.beginTerminationPreparation(); window.contentView = nil; window.close() }
        try await SelectionInteractionFixture.settle(host)
        let scroll = try XCTUnwrap(SelectionInteractionFixture.descendants(host).compactMap { $0 as? ReviewCollectionScrollView }.first)
        scroll.contentView.scroll(to: CGPoint(x: 0, y: scroll.documentView!.bounds.height - scroll.contentView.bounds.height))
        scroll.reflectScrolledClipView(scroll.contentView)
        try await SelectionInteractionFixture.settle(host)
        try SelectionInteractionFixture.clickControl(L10n.text("Change decision for \(store.items[0].displayName)"), in: host, window: window)
        try await SelectionInteractionFixture.settle(host)
        XCTAssertEqual(store.currentIndex, 99)

        store.filter.excludedMediaKinds = [.photo]
        try await SelectionInteractionFixture.settle(host)
        XCTAssertTrue(store.visibleIndices.isEmpty)
        store.setIndex(98)
        store.filter.excludedMediaKinds = []
        try await SelectionInteractionFixture.settle(host)
        XCTAssertEqual(store.currentIndex, 98)
        let restoredScroll = try XCTUnwrap(SelectionInteractionFixture.descendants(host).compactMap { $0 as? ReviewCollectionScrollView }.first)
        restoredScroll.contentView.scroll(to: CGPoint(x: 0, y: restoredScroll.documentView!.bounds.height - restoredScroll.contentView.bounds.height))
        restoredScroll.reflectScrolledClipView(restoredScroll.contentView)
        try await SelectionInteractionFixture.settle(host)
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero,
            modifierFlags: [.numericPad, .function], timestamp: 0, windowNumber: 0, context: nil,
            characters: "\u{F702}", charactersIgnoringModifiers: "\u{F702}", isARepeat: false, keyCode: 123))
        XCTAssertTrue(SessionView(store: store).handleKey(event, context: .focusedSession))
        try await SelectionInteractionFixture.settle(host)
        XCTAssertEqual(store.currentIndex, 99)
        try SelectionInteractionFixture.assertCurrentVisible(store, in: restoredScroll)
    }

    private func navigateRight(_ store: SessionStore) throws {
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero,
            modifierFlags: [.numericPad, .function], timestamp: 0, windowNumber: 0, context: nil,
            characters: "\u{F703}", charactersIgnoringModifiers: "\u{F703}", isARepeat: false, keyCode: 124))
        XCTAssertTrue(SessionView(store: store).handleKey(event, context: .focusedSession))
    }
}
