import UIKit

/// What a photo that is held in the grid can be told. As in the viewer, No stands at the left of Yes. Delete
/// stands apart, at the other side of the photo.
enum HoldChoice: CaseIterable {
    case no, yes, delete

    var name: String {
        switch self {
        case .no: "No"
        case .yes: "Yes"
        case .delete: "Delete"
        }
    }

    var symbol: String {
        switch self {
        case .no: "xmark"
        case .yes: "checkmark"
        case .delete: "trash"
        }
    }
}

/// Which element a finger means that pressed a photo and now slides, in the same touch. A value without a clock
/// or a view, so that it can be played through.
struct HoldTouch {
    struct Target: Equatable { var choice: HoldChoice, frame: CGRect }
    enum Outcome: Equatable { case stay, close, choose(HoldChoice) }

    /// A thumb that rests is never still. Within this of where it was as the elements came, nothing is meant.
    static let still: CGFloat = 24
    /// For this long after they came he has not seen them, and a thumb that rested before a scroll is on its way.
    static let blind = 0.2
    /// A finger that leaves its place sooner than this was on its way before he could see anything, as a thumb
    /// that rested and now scrolls. Nothing in that touch is a choice.
    static let early = 0.15
    /// A slide this far to the side is No at the left and Yes at the right, wherever the elements stand. The grid
    /// scrolls up and down only, so nothing else can be meant, and it counts from the first moment.
    static let aside: CGFloat = 32
    /// Around an element, the finger is on it.
    static let margin: CGFloat = 14
    /// How far off its direction a slide may point, and how much further an element keeps a finger it has.
    static let spread = 25.0, grip = 8.0
    /// An element that stands steeper than this above or below the finger, its way aside by its way up, has to be
    /// reached. Towards it is how a thumb scrolls.
    static let steep = 0.45
    /// A slide that goes on this far beyond an element was not for it: a thumb that scrolls does that.
    static let past: CGFloat = 44

    /// Where the finger was as the elements came, which is not where it came down.
    let origin: CGPoint
    let targets: [Target]
    private(set) var hasMoved = false
    private var wasOnItsWay = false
    private(set) var aimed: HoldChoice?
    private var last: CGPoint
    /// Elements that came up right under the finger. They count once it has left them.
    private var underneath: [Target]

    init(origin: CGPoint, targets: [Target]) {
        (self.origin, self.targets, last) = (origin, targets, origin)
        underneath = targets.filter { Self.isOn($0, origin) }
    }

    private static func isOn(_ target: Target, _ point: CGPoint) -> Bool { target.frame.insetBy(dx: -margin, dy: -margin).contains(point) }

    /// How far a slide must go before its direction counts: part of the way to the element, so that a far one
    /// needs no long slide and a near one is not chosen by a twitch.
    static func reach(to target: CGRect, from origin: CGPoint) -> CGFloat {
        let way = hypot(max(target.minX - origin.x, 0, origin.x - target.maxX), max(target.minY - origin.y, 0, origin.y - target.maxY))
        return max(44, min(96, way * 0.4))
    }

    mutating func move(to point: CGPoint, after time: TimeInterval) {
        last = point
        underneath.removeAll { !Self.isOn($0, point) }
        let way = CGVector(dx: point.x - origin.x, dy: point.y - origin.y), length = hypot(way.dx, way.dy)
        let isSideways = abs(way.dx) > abs(way.dy) * 1.2
        if length > Self.still, !hasMoved { (hasMoved, wasOnItsWay) = (true, time < Self.early && !isSideways) }
        guard hasMoved, !wasOnItsWay, time >= Self.blind || isSideways else { return aimed = nil }
        // On an element, whatever the way there was. Between two, the one it had keeps it.
        let under = targets.filter { time >= Self.blind && Self.isOn($0, point) && !underneath.contains($0) }.sorted { distance(point, $0) < distance(point, $1) }
        if let nearest = under.first {
            if under.contains(where: { $0.choice == aimed }) && under.count > 1 && distance(point, under[1]) - distance(point, nearest) < Self.margin { return }
            if under.count == 1 || distance(point, under[1]) - distance(point, nearest) >= Self.margin / 2 { return aimed = nearest.choice }
        }
        if isSideways, abs(way.dx) >= Self.aside { return aimed = way.dx < 0 ? .no : .yes }
        // Or heading for one: far enough, not past it, and plainly for that one and not its neighbour.
        // Never for Delete, and not for one straight above or below the finger: those have to be reached.
        let angles = targets.map { target in (target: target, angle: Self.angle(way, CGVector(dx: target.frame.midX - origin.x, dy: target.frame.midY - origin.y))) }.sorted { $0.angle < $1.angle }
        func holds(_ target: Target, _ angle: Double, extra: Double) -> Bool {
            let to = CGVector(dx: target.frame.midX - origin.x, dy: target.frame.midY - origin.y)
            guard target.choice != .delete, abs(to.dx) > abs(to.dy) * Self.steep else { return false }
            let far = hypot(to.dx, to.dy) + target.frame.width / 2 + Self.past
            return angle <= Self.spread + extra && length >= Self.reach(to: target.frame, from: origin) - (extra > 0 ? 10 : 0) && length <= far
        }
        guard let best = angles.first else { return aimed = nil }
        if let now = angles.first(where: { $0.target.choice == aimed }), now.angle <= best.angle + Self.grip, holds(now.target, now.angle, extra: Self.grip) { return }
        let isPlain = angles.count < 2 || angles[1].angle - best.angle >= Self.grip / 2
        aimed = isPlain && holds(best.target, best.angle, extra: 0) ? best.target.choice : nil
    }

    /// The elements have been there long enough now, and the finger may not have moved since.
    mutating func look(after time: TimeInterval) { move(to: last, after: time) }

    /// What letting go does. Without a move everything stays open, for a tap.
    var lifted: Outcome { aimed.map { .choose($0) } ?? (hasMoved ? .close : .stay) }

    private func distance(_ point: CGPoint, _ target: Target) -> CGFloat { hypot(point.x - target.frame.midX, point.y - target.frame.midY) }

    /// Between two directions, in degrees.
    private static func angle(_ a: CGVector, _ b: CGVector) -> Double {
        let lengths = hypot(a.dx, a.dy) * hypot(b.dx, b.dy)
        guard lengths > 0 else { return 180 }
        return Double(acos(max(-1, min(1, (a.dx * b.dx + a.dy * b.dy) / lengths)))) * 180 / .pi
    }
}

/// Where the photo and the elements stand, in the window. The row is above the photo, where a thumb that came
/// from below hides neither, and under a photo so far up that the row would reach into the bar. Its order is always the same.
struct HoldLayout: Equatable {
    static let side: CGFloat = 60, gap: CGFloat = 12, apart: CGFloat = 22
    /// Over a wide photo the row ends here, so that a thumb still gets to both of its ends.
    static let widest: CGFloat = 400
    /// The room an element takes as it grows under the finger.
    static let grown: CGFloat = 1.2

    var photo: CGRect
    var elements: [HoldTouch.Target]

    /// `ratio` is the photo's width by its height, `room` what the edges of the screen leave, and `bar` where the bar over the grid ends.
    init(tile: CGRect, ratio: CGFloat, room: CGRect, bar: CGFloat, choices: [HoldChoice]) {
        let side = Self.side, spare = side * (Self.grown - 1) / 2, row = side + Self.gap + spare
        // The photo whole, a little larger than it lay in its tile. Small tiles grow more: he has to see which it is.
        let ratio = ratio > 0 ? ratio : 1, filled = ratio > tile.width / max(tile.height, 1) ? CGSize(width: tile.height * ratio, height: tile.height) : CGSize(width: tile.width, height: tile.width / ratio)
        let grown = max(1.3, 150 / max(1, min(filled.width, filled.height)))
        let most = CGSize(width: room.width, height: room.height - row)
        let scale = min(grown, most.width / filled.width, most.height / filled.height)
        let size = CGSize(width: filled.width * scale, height: filled.height * scale)
        let x = max(room.minX, min(room.maxX - size.width, tile.midX - size.width / 2))
        let wished = tile.midY - size.height / 2, isBelow = wished - row < bar && size.height + row <= room.maxY - bar
        let y = isBelow ? max(bar, min(room.maxY - row - size.height, wished)) : max(room.minY + row, min(room.maxY - size.height, wished))
        let photo = CGRect(origin: CGPoint(x: x, y: y), size: size)
        self.photo = photo
        // Delete over the left end of the photo, No and Yes over the right one. Over a narrow photo the row is wider than it.
        let pair = side * 2 + Self.gap, hasDelete = choices.contains(.delete)
        let width = hasDelete ? max(side + Self.apart + pair, min(photo.width, Self.widest)) : pair
        let start = max(room.minX + spare, min(room.maxX - spare - width, photo.midX - width / 2))
        elements = choices.map { choice in
            let x = switch choice { case .delete: start; case .no: start + width - pair; case .yes: start + width - side }
            return HoldTouch.Target(choice: choice, frame: CGRect(x: x, y: isBelow ? photo.maxY + Self.gap : photo.minY - Self.gap - side, width: side, height: side))
        }
    }
}
