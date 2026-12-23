import CoreGraphics

/// The whole choice in one touch: hold a photo to see it large, slide sideways through its stack,
/// slide up for Yes or down for No, lift.
struct HoldGesture: Equatable, Sendable {
    let count: Int
    let first: Int
    let start: CGPoint
    /// Thumb travel per shot.
    let step: CGFloat
    private(set) var index: Int
    private(set) var verdict: Decision?

    static let reach: CGFloat = 64
    static let release: CGFloat = 40

    init(count: Int, first: Int, start: CGPoint, width: CGFloat) {
        self.count = count
        self.first = first
        self.start = start
        self.index = first
        // The wider side of the screen must hold every shot; the row wraps, so either way works.
        let room = max(start.x, width - start.x) - 24
        step = count > 1 ? min(40, max(8, room / CGFloat(count - 1))) : 40
    }

    mutating func move(to point: CGPoint) {
        let up = start.y - point.y
        switch verdict {
        case nil where abs(up) >= Self.reach: verdict = up > 0 ? .yes : .no
        case .yes where up < Self.release, .no where -up < Self.release: verdict = nil
        default: break
        }
        // Once the thumb has left the row it is deciding, not browsing.
        guard abs(up) < Self.release, count > 1 else { return }
        let steps = Int(((point.x - start.x) / step).rounded(.towardZero))
        index = ((first + steps) % count + count) % count
    }
}
