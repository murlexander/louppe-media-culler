import SwiftUI
import UIKit

/// The grid. A collection view, because a pinch needs to know which tile is under the fingers and
/// thousands of tiles must scroll without a pause.
final class GridController: UICollectionViewController, UICollectionViewDataSourcePrefetching {
    /// Tile sides to aim for, largest first. The width decides how many fit.
    static let sides: [CGFloat] = [190, 128, 98, 70, 50]

    struct Holding: Equatable {
        var stack: Stack
        var gesture: HoldGesture
    }

    var act: (Stack, GridAction) -> Void = { _, _ in }
    var hold: (Holding?) -> Void = { _ in }
    var decide: (Photo, Decision) -> Void = { _, _ in }
    var touched: (Bool) -> Void = { _ in }
    var densityChanged: (Int) -> Void = { _ in }

    private(set) var days: [Scan.Day] = []
    private var decisions = Decisions()
    private(set) var focus: String?
    private(set) var density: Int
    private var holding: Holding?
    private var width: CGFloat = 0
    private let selection = UISelectionFeedbackGenerator()
    private let impact = UIImpactFeedbackGenerator(style: .medium)

    init(density: Int) {
        self.density = density
        super.init(collectionViewLayout: GridLayout(columns: 4, headerHeight: DayHeader.height))
    }

    required init?(coder: NSCoder) { fatalError() }

    private var layout: GridLayout { collectionView.collectionViewLayout as! GridLayout }

    override func viewDidLoad() {
        super.viewDidLoad()
        collectionView.backgroundColor = .systemBackground
        collectionView.register(GridCell.self, forCellWithReuseIdentifier: "tile")
        collectionView.register(DayHeader.self, forSupplementaryViewOfKind: UICollectionView.elementKindSectionHeader, withReuseIdentifier: "day")
        collectionView.prefetchDataSource = self
        collectionView.alwaysBounceVertical = true
        collectionView.accessibilityIdentifier = "grid"
        // The title must stay readable over dark photos.
        collectionView.topEdgeEffect.style = .hard
        // One recognizer decides between the corner and the rest of a tile.
        collectionView.allowsSelection = false
        collectionView.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
        let press = UILongPressGestureRecognizer(target: self, action: #selector(held))
        press.minimumPressDuration = 0.22
        collectionView.addGestureRecognizer(press)
        collectionView.addGestureRecognizer(UIPinchGestureRecognizer(target: self, action: #selector(pinched)))
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (self: Self, _) in
            self.layout.headerHeight = DayHeader.height
            self.layout.invalidateLayout()
        }
        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self]) { (self: Self, _) in self.refresh() }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard collectionView.bounds.width != width else { return }
        // A new window width keeps the reader's place.
        let anchor = middle()
        width = collectionView.bounds.width
        guard width > 0 else { return }
        let next = GridLayout(columns: columns(density), headerHeight: DayHeader.height)
        collectionView.setCollectionViewLayout(next, animated: false)
        collectionView.layoutIfNeeded()
        if let anchor { collectionView.contentOffset = next.offset(keeping: anchor) }
        refresh()
    }

    // MARK: Content

    func update(days: [Scan.Day], decisions: Decisions, focus: String?) {
        let marksChanged = decisions != self.decisions, focusChanged = focus != self.focus
        self.decisions = decisions
        self.focus = focus
        if days != self.days {
            // Regrouping changes what lies above. Hold on to the first photo in view.
            let kept = anchorPhoto()
            self.days = days
            collectionView.reloadData()
            collectionView.layoutIfNeeded()
            if let kept, let index = index(ofPhoto: kept.photo, near: kept.date) {
                collectionView.contentOffset = layout.offset(keeping: (index, kept.center))
            }
        } else if marksChanged || focusChanged {
            refresh()
        }
        if focusChanged, let focus { reveal(focus, animated: true) }
    }

    private func refresh() {
        for index in collectionView.indexPathsForVisibleItems {
            if let cell = collectionView.cellForItem(at: index) as? GridCell { configure(cell, at: index) }
        }
    }

    private func configure(_ cell: GridCell, at index: IndexPath) {
        let stack = days[index.section].stacks[index.item]
        cell.show(stack, decisions: decisions, pixels: pixels, isFocused: stack.id == focus)
        cell.perform = { [weak self] in self?.act(stack, $0) }
    }

    private var pixels: Int {
        Int((collectionView.bounds.width / CGFloat(max(1, layout.columns)) * traitCollection.displayScale).rounded(.up))
    }

    private func stack(at index: IndexPath) -> Stack { days[index.section].stacks[index.item] }

    func index(of id: String) -> IndexPath? {
        for (section, day) in days.enumerated() {
            if let item = day.stacks.firstIndex(where: { $0.id == id }) { return IndexPath(item: item, section: section) }
        }
        return nil
    }

    /// The tile now holding a photo, or the nearest one in time if the photo is hidden.
    private func index(ofPhoto id: String, near date: Date) -> IndexPath? {
        var before: IndexPath?
        for (section, day) in days.enumerated() {
            for (item, stack) in day.stacks.enumerated() {
                if stack.photos.contains(where: { $0.id == id }) { return IndexPath(item: item, section: section) }
                if stack.date <= date { before = IndexPath(item: item, section: section) }
            }
        }
        return before ?? (days.isEmpty ? nil : IndexPath(item: 0, section: 0))
    }

    private func anchorPhoto() -> (photo: String, date: Date, center: CGPoint)? {
        let top = collectionView.contentOffset.y + collectionView.adjustedContentInset.top
        guard top > 1 else { return nil }
        let first = collectionView.indexPathsForVisibleItems.sorted().first { layout.frame(at: $0).midY >= top }
        guard let first else { return nil }
        let cover = stack(at: first).photos[0]
        return (cover.id, cover.date, CGPoint(x: 0, y: layout.frame(at: first).midY - collectionView.contentOffset.y))
    }

    private func middle() -> (index: IndexPath, center: CGPoint)? {
        let visible = collectionView.indexPathsForVisibleItems.sorted()
        guard !visible.isEmpty, collectionView.contentOffset.y > -collectionView.adjustedContentInset.top + 1 else { return nil }
        let index = visible[visible.count / 2]
        return (index, CGPoint(x: 0, y: layout.frame(at: index).midY - collectionView.contentOffset.y))
    }

    /// Scrolls only if the tile is not already in full view, so that coming back changes nothing.
    func reveal(_ id: String, animated: Bool) {
        guard let index = index(of: id) else { return }
        let frame = layout.frame(at: index)
        let visible = collectionView.bounds.inset(by: collectionView.adjustedContentInset)
        guard !visible.contains(frame.insetBy(dx: 0, dy: 1)) else { return }
        let animated = animated && !UIAccessibility.isReduceMotionEnabled
        collectionView.scrollToItem(at: index, at: frame.minY < visible.minY ? .top : .bottom, animated: animated)
    }

    func frameOnScreen(of id: String) -> CGRect? {
        index(of: id).map { collectionView.convert(layout.frame(at: $0), to: nil) }
    }

    /// The tile an arrow key leads to.
    func neighbour(of id: String?, _ direction: UIKeyboardHIDUsage) -> String? {
        guard let id, let index = index(of: id) else {
            return collectionView.indexPathsForVisibleItems.sorted().first { collectionView.bounds.inset(by: collectionView.adjustedContentInset).contains(layout.frame(at: $0)) }
                .map { stack(at: $0).id } ?? days.first?.stacks.first?.id
        }
        let flat = days.flatMap(\.stacks)
        let place = flat.firstIndex { $0.id == id }!
        switch direction {
        case .keyboardLeftArrow: return flat[max(0, place - 1)].id
        case .keyboardRightArrow: return flat[min(flat.count - 1, place + 1)].id
        case .keyboardUpArrow, .keyboardDownArrow:
            let down = direction == .keyboardDownArrow
            var target = IndexPath(item: index.item + (down ? layout.columns : -layout.columns), section: index.section)
            let column = index.item % layout.columns
            if target.item < 0 {
                guard target.section > 0 else { return id }
                let above = days[target.section - 1].stacks.count
                let lastRow = (above - 1) / layout.columns * layout.columns
                target = IndexPath(item: min(above - 1, lastRow + column), section: target.section - 1)
            } else if target.item >= days[target.section].stacks.count {
                let rows = (days[target.section].stacks.count - 1) / layout.columns
                if index.item / layout.columns < rows {
                    target.item = days[target.section].stacks.count - 1
                } else {
                    guard target.section + 1 < days.count else { return id }
                    target = IndexPath(item: min(column, days[target.section + 1].stacks.count - 1), section: target.section + 1)
                }
            }
            return stack(at: target).id
        default: return id
        }
    }

    // MARK: Touch

    @objc private func tapped(_ tap: UITapGestureRecognizer) {
        let point = tap.location(in: collectionView)
        guard let index = collectionView.indexPathForItem(at: point) else { return }
        let stack = stack(at: index), frame = layout.frame(at: index)
        let corner = max(44, frame.width * 0.42)
        let fromEdge = collectionView.effectiveUserInterfaceLayoutDirection == .rightToLeft ? point.x - frame.minX : frame.maxX - point.x
        if frame.width >= GridCell.smallestMarkable, fromEdge < corner, frame.maxY - point.y < corner {
            impact.impactOccurred(intensity: 0.7)
            act(stack, stack.decision(decisions) == nil ? .yes : .clear)
        } else {
            act(stack, .open)
        }
    }

    @objc private func held(_ press: UILongPressGestureRecognizer) {
        let point = press.location(in: view)
        switch press.state {
        case .began:
            guard let index = collectionView.indexPathForItem(at: press.location(in: collectionView)) else { return }
            let stack = stack(at: index)
            let first = stack.photos.firstIndex(of: stack.cover(decisions)) ?? 0
            holding = Holding(stack: stack, gesture: HoldGesture(count: stack.count, first: first, start: point, width: view.bounds.width))
            touched(true)
            selection.prepare(); impact.prepare()
            impact.impactOccurred(intensity: 0.5)
            hold(holding)
        case .changed:
            guard var next = holding else { return }
            next.gesture.move(to: point)
            guard next != holding else { return }
            if next.gesture.verdict != holding?.gesture.verdict { impact.impactOccurred() } else { selection.selectionChanged() }
            holding = next
            hold(next)
        case .ended:
            if let holding, let verdict = holding.gesture.verdict { decide(holding.stack.photos[holding.gesture.index], verdict) }
            endHold()
        case .cancelled, .failed: endHold()
        default: break
        }
    }

    private func endHold() {
        holding = nil
        hold(nil)
        touched(false)
    }

    private func columns(_ density: Int) -> Int {
        max(2, Int((collectionView.bounds.width / Self.sides[density]).rounded()))
    }

    @objc private func pinched(_ pinch: UIPinchGestureRecognizer) {
        guard pinch.state == .changed else { return }
        let step = pinch.scale > 1.28 ? -1 : pinch.scale < 0.78 ? 1 : 0
        guard step != 0 else { return }
        pinch.scale = 1
        setDensity(density + step, around: pinch.location(in: collectionView))
    }

    /// Changes the tile size around a point, or around the middle of the screen.
    func setDensity(_ wanted: Int, around point: CGPoint? = nil) {
        let next = max(0, min(Self.sides.count - 1, wanted))
        guard next != density, columns(next) != layout.columns else { density = next; return }
        density = next
        densityChanged(next)
        var anchor = middle()
        if let point, let index = collectionView.indexPathForItem(at: point) {
            anchor = (index, CGPoint(x: 0, y: layout.frame(at: index).midY - collectionView.contentOffset.y))
        }
        let layout = GridLayout(columns: columns(next), headerHeight: DayHeader.height)
        layout.anchor = anchor
        collectionView.setCollectionViewLayout(layout, animated: !UIAccessibility.isReduceMotionEnabled) { [weak self] _ in
            layout.anchor = nil
            self?.refresh()
        }
        if UIAccessibility.isReduceMotionEnabled { layout.anchor = nil }
        refresh()
    }

    // MARK: Scrolling

    override func scrollViewWillBeginDragging(_ scrollView: UIScrollView) { touched(true) }
    override func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) { if !decelerate { touched(false) } }
    override func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { touched(false) }

    // MARK: Data source

    override func numberOfSections(in collectionView: UICollectionView) -> Int { days.count }
    override func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { days[section].stacks.count }

    override func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "tile", for: indexPath) as! GridCell
        configure(cell, at: indexPath)
        return cell
    }

    override func collectionView(_ collectionView: UICollectionView, viewForSupplementaryElementOfKind kind: String, at indexPath: IndexPath) -> UICollectionReusableView {
        let header = collectionView.dequeueReusableSupplementaryView(ofKind: kind, withReuseIdentifier: "day", for: indexPath) as! DayHeader
        header.show(days[indexPath.section].id)
        return header
    }

    private func covers(_ indexPaths: [IndexPath]) -> [String] {
        indexPaths.compactMap { index in
            guard index.section < days.count, index.item < days[index.section].stacks.count else { return nil }
            return stack(at: index).cover(decisions).id
        }
    }

    func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
        ImageLoader.shared.startCaching(covers(indexPaths), side: pixels)
    }

    func collectionView(_ collectionView: UICollectionView, cancelPrefetchingForItemsAt indexPaths: [IndexPath]) {
        ImageLoader.shared.stopCaching(covers(indexPaths), side: pixels)
    }
}
