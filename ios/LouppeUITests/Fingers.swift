import XCTest

/// Touches with exact timing, one path for each finger. XCUITest's own drags cannot rest, slow
/// down or add a finger, and those are what a push on the strip must tell apart. Test code only: the classes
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
        if background { DispatchQueue.global().async { if !go(ready, selector, nil) { XCTFail("the touch was not played") } } } else { XCTAssertTrue(go(ready, selector, nil)) }
    }
}

extension XCTestCase {
    /// A picture of the screen once it stands still, for a run with SHOTS. Any other run takes none and waits for nothing.
    @MainActor func shot(_ name: String) {
        guard let folder = ProcessInfo.processInfo.environment["POCKET_SHOTS"] else { return }
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        sleep(1)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
    }
}

extension XCUIApplication {
    struct Tile: Equatable { var label: String, value: String, frame: CGRect }

    /// The counter stands in the viewer and nowhere else.
    var place: XCUIElement { descendants(matching: .any)["position"].firstMatch }

    /// Something in the bar or the panel. A toggle there need not count as a button.
    func control(_ name: String) -> XCUIElement { descendants(matching: .any)[name].firstMatch }

    /// A choice or a button in the panel. The line under the title can begin with the same words.
    func choice(_ name: String) -> XCUIElement {
        let types = [XCUIElement.ElementType.button, .switch, .toggle].map(\.rawValue)
        return descendants(matching: .any).matching(NSPredicate(format: "elementType IN %@ AND (label == %@ OR label BEGINSWITH %@)", types, name, name + ",")).firstMatch
    }

    /// What just happened: a short one is the line under the title, which the system makes, a long one the app's own text.
    var notice: XCUIElement {
        staticTexts.matching(NSPredicate(format: "identifier == 'notice' OR label BEGINSWITH 'Deleted ' OR label BEGINSWITH 'Nothing was ' OR label BEGINSWITH 'Undid ' OR label BEGINSWITH 'Put back '")).firstMatch
    }

    /// Opens or closes the panel with the filter button, unless it is so already.
    func panel(isOpen: Bool, line: UInt = #line) {
        let group = control("group")
        // Alone at the foot of the panel the button counts as the whole row, and only its sign takes the tap.
        if group.exists != isOpen { control("filter type").coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5)).withOffset(CGVector(dx: 24, dy: 0)).tap() }
        XCTAssertTrue(isOpen ? group.waitForExistence(timeout: 5) : group.waitForNonExistence(timeout: 5), line: line)
        sleep(1)
    }

    /// The grid opens at its newest photos. A tap on the clock leads to the oldest.
    func toTheOldest() {
        coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: frame.midX, dy: 8)).tap()
        sleep(2)
    }

    /// The photo slides down, and the grid is there again, with every mark as it was. The grid stands behind
    /// the viewer, so its tiles can be read before and after.
    func leaveViewer(line: UInt = #line) {
        let before = marks()
        let pane = images.matching(identifier: "pane").firstMatch
        pane.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)).press(forDuration: 0.02, thenDragTo: pane.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8)), withVelocity: .default, thenHoldForDuration: 0)
        XCTAssertTrue(place.waitForNonExistence(timeout: 5), "the viewer is still there", line: line)
        let after = marks(), both = before.keys.filter { after[$0] != nil }
        if both.isEmpty { print("NOTE no tile in view before and after") }
        for label in both { XCTAssertEqual(after[label], before[label], "leaving marked \(label)", line: line) }
    }

    /// The marks of the tiles whose label no other tile has.
    private func marks() -> [String: String] {
        Dictionary(grouping: tiles(), by: \.label).compactMapValues { $0.count == 1 ? $0[0].value : nil }
    }

    /// The tiles in full view between the bars.
    func tilesInView() -> [Tile] {
        // The bar ends at 116 on an iPhone and at 84 on an iPad.
        let top: CGFloat = frame.width >= 700 ? 80 : 110, end = frame.maxY - 130
        // A picture of the screen that is taken while the grid changes can be without tiles.
        for _ in 0..<5 {
            let found = tiles().filter { $0.frame.minY > top && $0.frame.maxY < end }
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
