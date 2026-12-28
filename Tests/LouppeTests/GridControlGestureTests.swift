import AppKit
import SwiftUI
import XCTest
@testable import Louppe

@MainActor
final class GridControlGestureTests: XCTestCase {
    private static var retainedWindows: [NSWindow] = []

    func testNativeRatingButtonCountsEveryClickInMultiClickSequence() throws {
        _ = NSApplication.shared
        let state = HostedGridControlDragState()
        let store = readyStore()
        let tileFrame = CGRect(x: 0, y: 0, width: 170, height: 170)
        let hostingView = NSHostingView(
            rootView: HostedGridControlDragFixture(
                state: state,
                tileFrames: [0: tileFrame],
                controlPlacement: .rating
            ) {
                GridCellActions(store: store, index: 0).cycleRating()
            }
        )
        hostingView.frame = tileFrame
        let window = NSWindow(
            contentRect: tileFrame,
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentView = hostingView
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        window.orderBack(nil)
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))

        // SwiftUI's top-trailing 40-point target maps to the upper-right of
        // this AppKit window. Native clickCount values 2 and 3 must remain
        // intentional activations, even with the Grid's ancestor drag gesture.
        let ratingPoint = CGPoint(x: 150, y: 150)
        try sendClick(
            in: window,
            at: ratingPoint,
            firstEventNumber: 10,
            clickCount: 1
        )
        XCTAssertEqual(store.items[0].rating, .yes)
        try sendClick(
            in: window,
            at: ratingPoint,
            firstEventNumber: 12,
            clickCount: 2
        )
        XCTAssertEqual(store.items[0].rating, .no)
        try sendClick(
            in: window,
            at: ratingPoint,
            firstEventNumber: 14,
            clickCount: 3
        )

        XCTAssertEqual(state.buttonActivations, 3)
        XCTAssertEqual(store.items[0].rating, .undecided)

        // The compact visible circle keeps its larger native target, including
        // the inner corner outside the 20-point glyph.
        try sendClick(
            in: window,
            at: CGPoint(x: 125, y: 125),
            firstEventNumber: 16,
            clickCount: 1
        )
        XCTAssertEqual(state.buttonActivations, 4)
        XCTAssertEqual(store.items[0].rating, .yes)
        XCTAssertEqual(store.currentIndex, 0)
        XCTAssertEqual(state.rubberBandChanges, 0)
        window.orderOut(nil)
        Self.retainedWindows.append(window)
    }

    private func sendClick(
        in window: NSWindow,
        at point: CGPoint,
        firstEventNumber: Int,
        clickCount: Int,
        modifierFlags: NSEvent.ModifierFlags = [],
        settleRunLoop: Bool = true
    ) throws {
        window.sendEvent(
            try mouseEvent(
                .leftMouseDown,
                at: point,
                in: window,
                eventNumber: firstEventNumber,
                pressure: 1,
                clickCount: clickCount,
                modifierFlags: modifierFlags
            )
        )
        window.sendEvent(
            try mouseEvent(
                .leftMouseUp,
                at: point,
                in: window,
                eventNumber: firstEventNumber + 1,
                pressure: 0,
                clickCount: clickCount,
                modifierFlags: modifierFlags
            )
        )
        if settleRunLoop {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
    }

    private func mouseEvent(
        _ type: NSEvent.EventType,
        at point: CGPoint,
        in window: NSWindow,
        eventNumber: Int,
        pressure: Float,
        clickCount: Int = 1,
        modifierFlags: NSEvent.ModifierFlags = []
    ) throws -> NSEvent {
        try XCTUnwrap(
            NSEvent.mouseEvent(
                with: type,
                location: point,
                modifierFlags: modifierFlags,
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: eventNumber,
                clickCount: clickCount,
                pressure: pressure
            )
        )
    }

    private func readyStore() -> SessionStore {
        let store = SessionStore()
        store.items = [
            PhotoItem(
                id: "RATING.JPG",
                primaryURL: URL(fileURLWithPath: "/tmp/RATING.JPG"),
                pairedURL: nil,
                captureDate: nil,
                cameraModel: nil,
                lensModel: nil,
                fileSize: 1
            ),
            PhotoItem(
                id: "SECOND.JPG",
                primaryURL: URL(fileURLWithPath: "/tmp/SECOND.JPG"),
                pairedURL: nil,
                captureDate: nil,
                cameraModel: nil,
                lensModel: nil,
                fileSize: 1
            )
        ]
        store.sort = PhotoSort(key: .name, ascending: true)
        store.phase = .ready
        return store
    }
}

@MainActor
private final class HostedGridControlDragState: ObservableObject {
    @Published var buttonActivations = 0
    @Published var ancestorDragEvaluations = 0
    @Published var rubberBandChanges = 0
}

private struct HostedGridControlDragFixture: View {
    @ObservedObject var state: HostedGridControlDragState
    let tileFrames: [Int: CGRect]
    var controlPlacement: HostedGridControlPlacement = .center
    var onActivation: () -> Void = {}

    var body: some View {
        ZStack(alignment: controlPlacement == .rating ? .topTrailing : .center) {
            Color.gray
            Button {
                state.buttonActivations += 1
                onActivation()
            } label: {
                Group {
                    if controlPlacement == .rating {
                        RatingBadge(rating: .yes, size: TileBadgeLayout.height)
                            .frame(
                                width: TileBadgeLayout.decisionTargetSize,
                                height: TileBadgeLayout.decisionTargetSize,
                                alignment: .topTrailing
                            )
                    } else {
                        Color.green.frame(width: 40, height: 40)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(controlPlacement == .rating ? TileBadgeLayout.inset : 0)
        }
        .frame(width: 170, height: 170)
        .contentShape(Rectangle())
        .simultaneousGesture(
            DragGesture(minimumDistance: 8, coordinateSpace: .local)
                .onChanged { value in
                    state.ancestorDragEvaluations += 1
                    guard GridRubberBandHitTest.shouldTrackCanvasDrag(
                        startingAt: value.startLocation,
                        tileFrames: tileFrames,
                        playableVideoIndices: [0]
                    ) else { return }
                    state.rubberBandChanges += 1
                }
        )
    }
}

private enum HostedGridControlPlacement {
    case center
    case rating
}
