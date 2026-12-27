import SwiftUI
import UIKit

/// The grid. A collection view, because a pinch needs to know which tile is under the fingers and
/// thousands of tiles must scroll without a pause.
final class GridController: UICollectionViewController, UICollectionViewDataSourcePrefetching {
    /// Tile sides to aim for, largest first. The width decides how many fit, at least two in a row.
    private static let sides: [CGFloat] = [380, 190, 128, 98, 70, 50]
    /// One photo in a row, whole and as wide as the screen.
    static let feed = 0
    /// The steps from there to the smallest tiles, and the one a new user starts at.
    static let densities = 0...sides.count, usualDensity = 4

    /// How many photos a step puts in a row of this width.
    static func columns(_ density: Int, width: CGFloat) -> Int {
        density == feed ? 1 : max(2, Int((width / sides[density - 1]).rounded()))
    }

    /// The step to take from one, over those that a narrow screen shows alike. None at the end.
    static func density(after density: Int, larger: Bool, width: CGFloat) -> Int? {
        let now = columns(density, width: width)
        return larger ? densities.last { $0 < density && columns($0, width: width) != now } : densities.first { $0 > density && columns($0, width: width) != now }
    }

    var act: (Stack, GridAction) -> Void = { _, _ in }
    var touched: (Bool) -> Void = { _ in }
    var densityChanged: (Int) -> Void = { _ in }
    var focusLeft: () -> Void = {}

    private(set) var days: [Scan.Day] = []
    private var decisions = Decisions()
    private(set) var focus: String?
    private(set) var density: Int
    private var onCard: (String) -> GridCell.CardState? = { _ in nil }
    /// Counts every change to what the tiles show. A tile carries the number it was last filled in with.
    private var revision = 0
    /// Where he last scrolled to. Going through the filters and back leads there again, though a filter
    /// with few photos had no such place.
    private var place = Place.top
    private var hasMoved = false
    private var restingTop: CGFloat = 0
    /// The heights of what SwiftUI lays over the grid above and below. It does not tell a controller.
    var bars = UIEdgeInsets.zero { didSet { if bars != oldValue { additionalSafeAreaInsets = bars } } }
    private var width: CGFloat = 0
    private var height: CGFloat = 0
    private let impact = UIImpactFeedbackGenerator(style: .medium)

    init(density: Int) {
        self.density = density
        super.init(collectionViewLayout: GridLayout(columns: 4, headerHeight: DayHeader.height, ratio: { _ in 1 }))
    }

    required init?(coder: NSCoder) { fatalError() }

    private var layout: GridLayout { collectionView.collectionViewLayout as! GridLayout }

    override func viewDidLoad() {
        super.viewDidLoad()
        collectionView = TileCollectionView(frame: view.bounds, collectionViewLayout: collectionViewLayout)
        collectionView.dataSource = self
        collectionView.delegate = self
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
        // Without it, a finger that rests on a photo a little too long for a tap would do nothing.
        collectionView.addGestureRecognizer(UILongPressGestureRecognizer(target: self, action: #selector(held)))
        collectionView.addGestureRecognizer(UIPinchGestureRecognizer(target: self, action: #selector(pinched)))
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (self: Self, _) in
            self.layout.headerHeight = DayHeader.height
            self.layout.invalidateLayout()
        }
        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self]) { (self: Self, _) in self.refresh() }
    }

    private func makeLayout(_ density: Int) -> GridLayout {
        GridLayout(columns: Self.columns(density, width: collectionView.bounds.width), headerHeight: DayHeader.height) { [weak self] index in
            guard let self, index.section < days.count, index.item < days[index.section].stacks.count else { return 1 }
            // The first shot of a stack, whichever is on top: a mark must not move what lies below.
            return stack(at: index).photos[0].aspectRatio
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // Whole photos are as high as the window allows, so there the height counts too.
        guard collectionView.bounds.width != width || layout.columns == 1 && collectionView.bounds.height != height else { return }
        // A new window size keeps the reader's place.
        let anchor = middle(), wasFlying = collectionView.isDecelerating
        hasMoved = hasMoved || width > 0
        (width, height) = (collectionView.bounds.width, collectionView.bounds.height)
        guard width > 0 else { return }
        let next = makeLayout(density)
        collectionView.setCollectionViewLayout(next, animated: false)
        collectionView.layoutIfNeeded()
        stopCaching()
        if let anchor { collectionView.contentOffset = next.offset(keeping: anchor) } else { collectionView.contentOffset.y = -collectionView.adjustedContentInset.top }
        if wasFlying { landed() }
        refresh()
    }

    /// Putting the grid somewhere ends its flight, and the system may not say so.
    private func landed() {
        DispatchQueue.main.async { [weak self] in
            guard let self, !collectionView.isTracking, !collectionView.isDecelerating else { return }
            touched(false)
        }
    }

    // MARK: Content

    private enum Place { case top, photo(String, Date, center: CGPoint) }

    func update(days: [Scan.Day], decisions: Decisions, focus: String?, onCard: @escaping (String) -> GridCell.CardState? = { _ in nil }) {
        let focusChanged = focus != self.focus
        self.onCard = onCard
        self.decisions = decisions
        self.focus = focus
        if days != self.days {
            // Regrouping or a filter changes what lies above. Hold on to the first photo in view.
            if hasMoved { place = placeInView(); hasMoved = false }
            let wasFlying = collectionView.isDecelerating
            defer { if wasFlying { landed() } }
            self.days = days
            stopCaching()
            collectionView.reloadData()
            collectionView.layoutIfNeeded()
            switch place {
            case .photo(let id, let date, let center):
                if let index = index(ofPhoto: id, near: date) { collectionView.contentOffset = layout.offset(keeping: (index, center)) }
            case .top: if !collectionView.isTracking { collectionView.contentOffset.y = -collectionView.adjustedContentInset.top }
            }
        } else {
            // A tile that has not changed is not drawn again.
            refresh()
        }
        if focusChanged, let focus { reveal(focus, animated: true) }
    }

    private func refresh() {
        revision += 1
        for index in collectionView.indexPathsForVisibleItems {
            if let cell = collectionView.cellForItem(at: index) as? GridCell { configure(cell, at: index) }
        }
    }

    /// The list makes tiles ready before they scroll into view, and `refresh` reaches only those
    /// in view. Such a tile has missed what changed meanwhile: a mark, the frame, or that its
    /// file can’t be read. It catches up as it comes into view.
    override func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        guard cell.tag != revision, let cell = cell as? GridCell, indexPath.section < days.count, indexPath.item < days[indexPath.section].stacks.count else { return }
        configure(cell, at: indexPath)
    }

    private func configure(_ cell: GridCell, at index: IndexPath) {
        cell.tag = revision
        let stack = days[index.section].stacks[index.item]
        cell.show(stack, decisions: decisions, size: size, isWhole: layout.columns == 1, isFocused: stack.id == focus, card: onCard(stack.cover(decisions).id))
        cell.perform = { [weak self] in self?.act(stack, $0) }
    }

    /// A photo as wide as the screen is the picture that the viewer opens with.
    private var size: ImageLoader.Size {
        layout.columns == 1 ? .preview : .tile(Int((collectionView.bounds.width / CGFloat(layout.columns) * traitCollection.displayScale).rounded(.up)))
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
        func find(_ isIt: (String) -> Bool) -> IndexPath? {
            for (section, day) in days.enumerated() {
                if let item = day.stacks.firstIndex(where: { $0.photos.contains { isIt($0.id) } }) { return IndexPath(item: item, section: section) }
            }
            return nil
        }
        if let exact = find({ $0 == id }) { return exact }
        // Where RAW and JPEG were put together or apart, the same photo has another name.
        if CardPhoto.isOnCard(id) {
            let shot = CardPhoto.shot(of: id)
            if let same = find({ CardPhoto.shot(of: $0) == shot }) { return same }
        }
        var before: IndexPath?
        for (section, day) in days.enumerated() {
            for (item, stack) in day.stacks.enumerated() where stack.date <= date { before = IndexPath(item: item, section: section) }
        }
        return before ?? (days.isEmpty ? nil : IndexPath(item: 0, section: 0))
    }

    private func placeInView() -> Place {
        // After a jump the visible tiles are the old ones until the next layout.
        collectionView.layoutIfNeeded()
        let top = collectionView.contentOffset.y + collectionView.adjustedContentInset.top
        guard top > 1, let first = collectionView.indexPathsForVisibleItems.sorted().first(where: { layout.frame(at: $0).midY >= top }) else { return .top }
        let cover = stack(at: first).photos[0]
        return .photo(cover.id, cover.date, center: CGPoint(x: 0, y: layout.frame(at: first).midY - collectionView.contentOffset.y))
    }

    private func middle() -> (index: IndexPath, center: CGPoint)? {
        let visible = collectionView.indexPathsForVisibleItems.sorted()
        // While a window is resized the bar changes its height too, so the top is also where it was a moment ago.
        guard !visible.isEmpty, collectionView.contentOffset.y > max(restingTop, -collectionView.adjustedContentInset.top) + 1 else { return nil }
        let index = visible[visible.count / 2]
        return (index, CGPoint(x: 0, y: layout.frame(at: index).midY - collectionView.contentOffset.y))
    }

    /// Scrolls only if the tile is not already in full view, so that coming back changes nothing.
    func reveal(_ id: String, animated: Bool) {
        guard let index = index(of: id) else { return }
        let frame = layout.frame(at: index)
        let visible = collectionView.bounds.inset(by: collectionView.adjustedContentInset)
        // Of a whole photo, most is enough: it may be higher than the room between the bars.
        let isInView = layout.columns == 1 ? visible.intersection(frame).height > 0.6 * min(frame.height, visible.height) : visible.contains(frame.insetBy(dx: 0, dy: 1))
        guard !isInView else { return }
        let animated = animated && !UIAccessibility.isReduceMotionEnabled
        hasMoved = true
        collectionView.scrollToItem(at: index, at: frame.minY < visible.minY ? .top : .bottom, animated: animated)
    }

    /// Shows where something just changed.
    func point(to id: String) {
        reveal(id, animated: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self, let index = index(of: id) else { return }
            (collectionView.cellForItem(at: index) as? GridCell)?.flash()
        }
    }

    /// The tile of a photo, or the nearest one before it where the filter leaves that photo out.
    func tile(of id: String, near date: Date) -> String? { index(ofPhoto: id, near: date).map { stack(at: $0).id } }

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
        let corner = layout.columns == 1 ? 72 : max(44, frame.width * 0.42)
        let fromEdge = collectionView.effectiveUserInterfaceLayoutDirection == .rightToLeft ? point.x - frame.minX : frame.maxX - point.x
        if frame.width >= GridCell.smallestMarkable, fromEdge < corner, frame.maxY - point.y < corner {
            impact.impactOccurred(intensity: 0.7)
            // As in Louppe, a shot with one file marked Yes gets the mark on both before a tap clears it.
            let shown = stack.cover(decisions).id
            act(stack, decisions[shown] == nil || decisions.onlyYes(of: shown) != nil ? .yes : .clear)
        } else {
            act(stack, .open)
        }
    }

    /// A long press opens the photo as a tap does, once and while the finger is still down.
    @objc private func held(_ press: UILongPressGestureRecognizer) {
        guard press.state == .began, let index = collectionView.indexPathForItem(at: press.location(in: collectionView)) else { return }
        impact.impactOccurred(intensity: 0.5)
        act(stack(at: index), .open)
    }

    @objc private func pinched(_ pinch: UIPinchGestureRecognizer) {
        guard pinch.state == .changed else { return }
        guard pinch.scale > 1.28 || pinch.scale < 0.78 else { return }
        step(larger: pinch.scale > 1, around: pinch.location(in: collectionView))
        pinch.scale = 1
    }

    func step(larger: Bool, around point: CGPoint? = nil) {
        if let next = Self.density(after: density, larger: larger, width: collectionView.bounds.width) { setDensity(next, around: point) }
    }

    /// Changes the tile size around a point, or around the middle of the screen.
    func setDensity(_ next: Int, around point: CGPoint? = nil) {
        guard next != density else { return }
        density = next
        densityChanged(next)
        hasMoved = true
        var anchor = middle()
        if let point, let index = collectionView.indexPathForItem(at: point) {
            anchor = (index, CGPoint(x: 0, y: layout.frame(at: index).midY - collectionView.contentOffset.y))
        }
        let layout = makeLayout(next)
        layout.anchor = anchor
        stopCaching()
        collectionView.setCollectionViewLayout(layout, animated: !UIAccessibility.isReduceMotionEnabled) { [weak self] _ in
            layout.anchor = nil
            self?.refresh()
        }
        if UIAccessibility.isReduceMotionEnabled { layout.anchor = nil }
        refresh()
    }

    // MARK: Scrolling

    override func scrollViewWillBeginDragging(_ scrollView: UIScrollView) { touched(true) }
    override func scrollViewDidScroll(_ scrollView: UIScrollView) { if scrollView.isTracking || scrollView.isDecelerating { hasMoved = true } }
    /// The keyboard's frame does not stay behind when he scrolls away from it. A key would mark a photo out of sight.
    private func cameToRest() {
        guard let focus, let index = index(of: focus), !collectionView.bounds.inset(by: collectionView.adjustedContentInset).intersects(layout.frame(at: index)) else { return }
        focusLeft()
    }
    /// The bars come a moment after the grid, and one may come later. A grid at its top stays there.
    override func scrollViewDidChangeAdjustedContentInset(_ scrollView: UIScrollView) {
        let top = -collectionView.adjustedContentInset.top, wasAtTop = collectionView.contentOffset.y <= restingTop + 1
        restingTop = top
        if wasAtTop, !collectionView.isTracking { collectionView.contentOffset.y = top }
    }
    override func scrollViewDidScrollToTop(_ scrollView: UIScrollView) { hasMoved = true; cameToRest() }
    override func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) { if !decelerate { touched(false); cameToRest() } }
    override func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { touched(false); cameToRest() }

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
        header.show(days[indexPath.section].title)
        return header
    }

    private func covers(_ indexPaths: [IndexPath]) -> [String] {
        indexPaths.compactMap { index in
            guard index.section < days.count, index.item < days[index.section].stacks.count else { return nil }
            return stack(at: index).cover(decisions).id
        }
    }

    func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
        ImageLoader.shared.startCaching(covers(indexPaths), size)
    }

    func collectionView(_ collectionView: UICollectionView, cancelPrefetchingForItemsAt indexPaths: [IndexPath]) {
        ImageLoader.shared.stopCaching(covers(indexPaths), size)
    }

    /// Photos that have been in view and are not any more. The list only says which ones it will not show
    /// after all, so what was read ahead and shown would be kept for the whole length of a trip.
    private var passed: [String] = []

    override func collectionView(_ collectionView: UICollectionView, didEndDisplaying cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        passed += covers([indexPath])
        // Of whole photos each counts, and of tiles a few rows do.
        guard passed.count >= (layout.columns == 1 ? 1 : 24) else { return }
        ImageLoader.shared.stopCaching(passed, size)
        passed = []
    }

    private func stopCaching() {
        passed = []
        ImageLoader.shared.stopCaching()
    }
}

/// The app moves its own frame with the arrow keys. An iPad would also look for something to focus
/// among all the tiles after every bit of scrolling, which took half of the main thread’s time.
private final class TileCollectionView: UICollectionView {
    override var preferredFocusEnvironments: [any UIFocusEnvironment] { [] }
    override var focusItemContainer: (any UIFocusItemContainer)? { nil }
}
