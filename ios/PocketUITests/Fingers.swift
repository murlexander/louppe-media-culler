import XCTest

/// Touches with exact timing, one path for each finger. XCUITest's own drags cannot rest, slow
/// down or add a finger, and those are what the hold must tell apart. Test code only: the classes
/// are private to XCTest.
@MainActor enum Fingers {
    typealias Path = [(point: CGPoint, time: Double)]

    static func line(_ a: CGPoint, _ b: CGPoint, from start: Double, to end: Double) -> Path {
        let steps = max(2, Int((end - start) * 60))
        return (0...steps).map { index in
            let part = Double(index) / Double(steps)
            return (CGPoint(x: a.x + (b.x - a.x) * part, y: a.y + (b.y - a.y) * part), start + (end - start) * part)
        }
    }

    static func play(_ paths: [Path], background: Bool = false) {
        typealias InitPath = @convention(c) (NSObject, Selector, CGPoint, Double) -> NSObject
        typealias Move = @convention(c) (NSObject, Selector, CGPoint, Double) -> Void
        typealias Lift = @convention(c) (NSObject, Selector, Double) -> Void
        typealias Go = @convention(c) (NSObject, Selector, UnsafeMutablePointer<NSError?>?) -> Bool
        func method<T>(_ object: NSObject, _ name: String, _ type: T.Type) -> T { unsafeBitCast(object.method(for: NSSelectorFromString(name)), to: type) }
        func make(_ name: String) -> NSObject {
            (NSClassFromString(name) as! NSObject.Type).perform(NSSelectorFromString("alloc"))!.takeUnretainedValue() as! NSObject
        }
        let record = make("XCSynthesizedEventRecord").perform(NSSelectorFromString("initWithName:"), with: "fingers")!.takeUnretainedValue() as! NSObject
        for points in paths {
            let raw = make("XCPointerEventPath")
            let path = method(raw, "initForTouchAtPoint:offset:", InitPath.self)(raw, NSSelectorFromString("initForTouchAtPoint:offset:"), points[0].point, points[0].time)
            for (point, time) in points.dropFirst() { method(path, "moveToPoint:atOffset:", Move.self)(path, NSSelectorFromString("moveToPoint:atOffset:"), point, time) }
            method(path, "liftUpAtOffset:", Lift.self)(path, NSSelectorFromString("liftUpAtOffset:"), points.last!.time + 0.01)
            record.perform(NSSelectorFromString("addPointerEventPath:"), with: path)
        }
        nonisolated(unsafe) let ready = record
        let selector = NSSelectorFromString("synthesizeWithError:"), go = method(record, "synthesizeWithError:", Go.self)
        if background { DispatchQueue.global().async { _ = go(ready, selector, nil) } } else { XCTAssertTrue(go(ready, selector, nil)) }
    }
}

extension XCUIApplication {
    struct Tile: Equatable { var label: String, value: String, frame: CGRect }

    /// The counter stands in the viewer and nowhere else.
    var place: XCUIElement { descendants(matching: .any)["position"].firstMatch }

    /// The photo slides down with Buttons and is pinched smaller with Dial, and the grid is there again.
    func leaveViewer(line: UInt = #line) {
        let pane = images.matching(identifier: "pane").firstMatch
        if buttons["flow"].label.contains("Dial") {
            pane.pinch(withScale: 0.4, velocity: -2)
            XCTAssertTrue(place.waitForNonExistence(timeout: 5), "the viewer is still there", line: line)
            return
        }
        pane.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)).press(forDuration: 0.02, thenDragTo: pane.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8)), withVelocity: .default, thenHoldForDuration: 0)
        XCTAssertTrue(place.waitForNonExistence(timeout: 5), "the viewer is still there", line: line)
    }

    /// The tiles in full view between the bars.
    func tilesInView() -> [Tile] {
        let end = frame.maxY - 130
        // A picture of the screen that is taken while the grid changes can be without tiles.
        for _ in 0..<5 {
            let found = tiles().filter { $0.frame.minY > 170 && $0.frame.maxY < end }
            if !found.isEmpty { return found }
            print("NOTE no tiles in view"); sleep(1)
        }
        return []
    }

    /// The tiles on the screen in the order of the grid. It asks the app once, because
    /// asking for each of 60 tiles in turn takes many seconds.
    func tiles() -> [Tile] {
        guard let tree = try? snapshot() else { return [] }
        var tiles: [Tile] = []
        func walk(_ element: any XCUIElementSnapshot) {
            if element.identifier == "tile" { tiles.append(Tile(label: element.label, value: element.value as? String ?? "", frame: element.frame)) } else { element.children.forEach(walk) }
        }
        walk(tree)
        return tiles.sorted { $0.frame.minY == $1.frame.minY ? $0.frame.minX < $1.frame.minX : $0.frame.minY < $1.frame.minY }
    }
}
