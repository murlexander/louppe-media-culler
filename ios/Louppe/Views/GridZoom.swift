import UIKit

/// The change from one tile size to the next, under two fingers and on its way after them. The tiles before and those
/// after lie on each other and grow or shrink together. The photo under the fingers has the same size and place in both,
/// and so have its neighbours. The rest passes from one to the other. The larger tiles always lie on top, because
/// only the smaller ones cover the whole screen all the way.
@MainActor final class GridZoom {
    /// The grid as it was: pictures of its tiles, which take no touches.
    private let before = UIView()
    private let grid: UICollectionView
    let layout: GridLayout
    private let index: Int
    /// The middle of that photo in both grids, and how much larger it gets.
    private let from: CGPoint, to: CGPoint, growth: CGFloat
    /// How much a finger has to pull for the whole way, as the logarithm of its scale.
    let way: CGFloat

    /// 0 is the grid before, and 1 the one after.
    private(set) var part: CGFloat = 0

    /// `grid` shows the tiles before. `change` gives it the layout after, with that photo as near to its place as it can stand.
    init(_ grid: UICollectionView, around index: Int, to layout: GridLayout, change: () -> Void) {
        let old = grid.collectionViewLayout as! GridLayout
        (self.grid, self.layout, self.index) = (grid, layout, index)
        let start = grid.contentOffset.y, frame = old.frame(at: index), height = old.pictureHeight(at: index)
        before.isUserInteractionEnabled = false
        before.layer.allowsGroupOpacity = false
        before.frame = CGRect(origin: .zero, size: grid.bounds.size)
        for cell in grid.visibleCells {
            guard let picture = cell.snapshotView(afterScreenUpdates: false) else { continue }
            picture.frame = cell.frame.offsetBy(dx: 0, dy: -start)
            before.addSubview(picture)
        }
        change()
        let new = layout.frame(at: index), end = grid.contentOffset.y
        from = CGPoint(x: frame.midX, y: frame.midY - start + end)
        to = CGPoint(x: new.midX, y: new.midY)
        growth = layout.pictureHeight(at: index) / max(1, height)
        way = log(CGFloat(old.columns) / CGFloat(layout.columns))
        before.frame.origin.y = end
        isLarger = layout.columns < old.columns
        // At the bottom, because the blur under the title has to stay above. The other tiles go below it in their layout.
        before.layer.zPosition = isLarger ? -1 : 0
        grid.insertSubview(before, at: 0)
        show(0)
    }

    let isLarger: Bool

    /// Where two fingers that have moved apart by this scale have brought it.
    func part(at scale: CGFloat) -> CGFloat { log(max(0.01, scale)) / way }
    /// The scale of the fingers that belongs to a part of the way.
    func scale(at part: CGFloat) -> CGFloat { exp(way * part) }

    func show(_ part: CGFloat) {
        // The smaller tiles are whole almost all the way: larger ones that do not reach the edge yet show them there.
        self.part = part
        let near = max(0, min(1, part)), place = CGPoint(x: from.x + (to.x - from.x) * near, y: from.y + (to.y - from.y) * near)
        func soft(_ low: CGFloat, _ high: CGFloat) -> CGFloat { let x = max(0, min(1, (near - low) / (high - low))); return x * x * (3 - 2 * x) }
        layout.zoom = GridLayout.Zoom(index: index, scale: pow(growth, part - 1), center: place, alpha: isLarger ? soft(0, 0.7) : soft(0, 0.1), isBelow: !isLarger)
        let scale = pow(growth, part), middle = before.center
        before.transform = CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: place.x - middle.x - scale * (from.x - middle.x), ty: place.y - middle.y - scale * (from.y - middle.y))
        before.alpha = 1 - (isLarger ? soft(0.9, 1) : soft(0.3, 1))
    }

    /// The grid after is what stands there now.
    func end() {
        layout.zoom = nil
        before.removeFromSuperview()
    }
}

/// A number on its way to its goal, without a bounce. It starts with the speed that the fingers had, and stops at any time.
@MainActor final class Spring {
    /// About a quarter of a second for the way.
    private static let pull: CGFloat = 22
    private let show: (_ value: CGFloat, _ isThere: Bool) -> Void
    private var link: CADisplayLink?
    private var last: CFTimeInterval = 0
    private var value: CGFloat = 0, goal: CGFloat = 0, speed: CGFloat = 0

    init(_ show: @escaping (CGFloat, Bool) -> Void) { self.show = show }

    func run(from value: CGFloat, to goal: CGFloat, speed: CGFloat) {
        stop()
        (self.value, self.goal, self.speed) = (value, goal, speed)
        let link = CADisplayLink(target: self, selector: #selector(turn))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        (self.link, last) = (link, CACurrentMediaTime())
    }

    func stop() {
        link?.invalidate()
        link = nil
    }

    @objc private func turn(_ link: CADisplayLink) {
        let time = min(0.05, max(0, link.targetTimestamp - last)), left = value - goal, push = speed + Self.pull * left, fade = exp(-Self.pull * time)
        last = link.targetTimestamp
        (value, speed) = (goal + (left + push * time) * fade, (speed - Self.pull * push * time) * fade)
        let isThere = abs(value - goal) < 0.002 && abs(speed) < 0.05
        if isThere { stop() }
        show(isThere ? goal : value, isThere)
    }
}
