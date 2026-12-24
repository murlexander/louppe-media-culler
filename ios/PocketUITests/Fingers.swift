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
