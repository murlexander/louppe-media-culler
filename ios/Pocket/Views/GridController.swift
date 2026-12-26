import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

/// The grid. A collection view, because a pinch needs to know which tile is under the fingers and
/// thousands of tiles must scroll without a pause.
final class GridController: UICollectionViewController, UICollectionViewDataSourcePrefetching, UIGestureRecognizerDelegate {
    /// Tile sides to aim for, largest first. The width decides how many fit.
    static let sides: [CGFloat] = [190, 128, 98, 70, 50]

    struct Holding: Equatable {
        /// The shots of the stack, or all photos shown where each stands alone.
        var photos: [Photo]
        var gesture: HoldGesture
        /// Where the finger came down, in the window.
        var finger = CGPoint.zero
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
    private var isGrouped = false
    private var marksOnCard: [String: GridCell.CardState] = [:]
    /// Counts every change to what the tiles show. A tile carries the number it was last filled in with.
    private var revision = 0
    private let press = HoldPress()
    private var holding: Holding?
    /// Where he last scrolled to. Going through the filters and back leads there again, though a filter
    /// with few photos had no such place.
    private var place = Place.top
    private var hasMoved = false
    private var restingTop: CGFloat = 0
    /// The heights of what SwiftUI lays over the grid above and below. It does not tell a controller.
    var bars = UIEdgeInsets.zero { didSet { if bars != oldValue { additionalSafeAreaInsets = bars } } }
    private var clock: Timer?
    private var lastTick: TimeInterval = 0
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
        press.addTarget(self, action: #selector(held))
        press.minimumPressDuration = HoldGesture.press
        press.delegate = self
        collectionView.addGestureRecognizer(press)
        collectionView.addGestureRecognizer(UIPinchGestureRecognizer(target: self, action: #selector(pinched)))
        NotificationCenter.default.addObserver(self, selector: #selector(cancelHold), name: UIApplication.willResignActiveNotification, object: nil)
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (self: Self, _) in
            self.layout.headerHeight = DayHeader.height
            self.layout.invalidateLayout()
        }
        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self]) { (self: Self, _) in self.refresh() }
    }

    private func makeLayout(_ density: Int) -> GridLayout {
        GridLayout(columns: columns(density), headerHeight: DayHeader.height)
    }

    override func viewWillTransition(to size: CGSize, with coordinator: any UIViewControllerTransitionCoordinator) {
        // The finger is now over another part of the screen, and means nothing by it.
        cancelHold()
        super.viewWillTransition(to: size, with: coordinator)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        cancelHold()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard collectionView.bounds.width != width else { return }
        cancelHold()
        // A new window width keeps the reader's place.
        let anchor = middle()
        hasMoved = hasMoved || width > 0
        width = collectionView.bounds.width
        guard width > 0 else { return }
        let next = makeLayout(density)
        collectionView.setCollectionViewLayout(next, animated: false)
        collectionView.layoutIfNeeded()
        if let anchor { collectionView.contentOffset = next.offset(keeping: anchor) }
        refresh()
    }

    // MARK: Content

    private enum Place { case top, photo(String, Date, center: CGPoint) }

    func update(days: [Scan.Day], decisions: Decisions, focus: String?, isGrouped: Bool = false, onCard: [String: GridCell.CardState] = [:]) {
        self.isGrouped = isGrouped
        let marksChanged = decisions != self.decisions, focusChanged = focus != self.focus
        let cardChanged = onCard != marksOnCard
        marksOnCard = onCard
        self.decisions = decisions
        self.focus = focus
        if days != self.days {
            // Regrouping or a filter changes what lies above. Hold on to the first photo in view.
            if hasMoved { place = placeInView(); hasMoved = false }
            self.days = days
            collectionView.reloadData()
            collectionView.layoutIfNeeded()
            switch place {
            case .photo(let id, let date, let center):
                if let index = index(ofPhoto: id, near: date) { collectionView.contentOffset = layout.offset(keeping: (index, center)) }
            case .top: if !collectionView.isTracking { collectionView.contentOffset.y = -collectionView.adjustedContentInset.top }
            }
        } else if marksChanged || focusChanged || cardChanged {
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
        cell.show(stack, decisions: decisions, pixels: pixels, isFocused: stack.id == focus, card: marksOnCard[stack.cover(decisions).id])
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
        let corner = max(44, frame.width * 0.42)
        let fromEdge = collectionView.effectiveUserInterfaceLayoutDirection == .rightToLeft ? point.x - frame.minX : frame.maxX - point.x
        if frame.width >= GridCell.smallestMarkable, fromEdge < corner, frame.maxY - point.y < corner {
            impact.impactOccurred(intensity: 0.7)
            // As in Louppe, a shot with one file marked Yes gets the mark on both before a tap clears it.
            let shown = stack.cover(decisions).id
            act(stack, decisions[shown] == nil || decisions.onlyYes(of: shown) != nil ? .yes : .clear)
        } else {
            // From here on the viewer says when the grid is free again.
            isMoving = false
            act(stack, .open)
        }
    }

    /// The list may start to scroll while the photo is up, for as long as the finger has not settled.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        other === collectionView.panGestureRecognizer
    }

    @objc private func held(_ press: HoldPress) {
        switch press.state {
        case .began:
            guard let index = collectionView.indexPathForItem(at: collectionView.convert(press.start, from: nil)) else { return }
            let stack = stack(at: index), start = view.convert(press.start, from: nil)
            // Where every photo stands alone, the row to slide through is the grid itself.
            let photos = isGrouped ? stack.photos : days.flatMap { $0.stacks.map { $0.photos[0] } }
            let first = isGrouped ? stack.photos.firstIndex(of: stack.cover(decisions)) ?? 0 : days[..<index.section].reduce(index.item) { $0 + $1.stacks.count }
            holding = Holding(photos: photos, gesture: HoldGesture(count: photos.count, first: first, start: start, width: view.bounds.width, isRow: !isGrouped), finger: press.start)
            isMoving = false
            touched(true)
            selection.prepare(); impact.prepare()
            impact.impactOccurred(intensity: 0.5)
            hold(holding)
            // A finger lying still reports nothing, yet time decides when a push stops being a scroll,
            // and large stacks run on at the edge.
            lastTick = ProcessInfo.processInfo.systemUptime
            clock = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
            RunLoop.main.add(clock!, forMode: .common)
            catchUp()
        case .changed: catchUp()
        case .ended:
            catchUp()
            let marked = holding.flatMap { held in held.gesture.verdict.map { (photo: held.photos[held.gesture.index], verdict: $0, isElsewhere: held.gesture.isRow && held.gesture.index != held.gesture.first) } }
            endHold()
            guard let marked else { return }
            decide(marked.photo, marked.verdict)
            // The finger may have gone further than the screen shows.
            if marked.isElsewhere { reveal(marked.photo.id, animated: true) }
        case .cancelled, .failed: endHold()
        default: break
        }
    }

    /// Feeds every reported place with the time it was reported for, however late it arrives.
    private func catchUp() {
        for sample in press.takeSamples() {
            follow { $0.move(to: self.view.convert(sample.point, from: nil), at: sample.time) }
        }
    }

    private func tick() {
        let now = ProcessInfo.processInfo.systemUptime
        defer { lastTick = now }
        // After a stall, movements still wait to be delivered. The clock must not judge the finger before them.
        guard now - lastTick < 0.25 else { return }
        follow {
            $0.move(to: self.view.convert(self.press.point, from: nil), at: now - self.press.downTime)
            _ = $0.runOn()
        }
    }

    private func follow(_ change: (inout HoldGesture) -> Void) {
        guard var next = holding else { return }
        change(&next.gesture)
        guard let before = holding?.gesture, next.gesture != before else { return }
        if next.gesture.phase == .scrolling { return endHold() }
        // A list that already moved under the finger is being scrolled, whatever the clock says.
        if before.phase == .settling, abs(collectionView.contentOffset.y - press.startOffset) > 4 { return endHold() }
        if before.phase == .settling, next.gesture.phase != .settling {
            // From here on the finger browses or decides, and the list stays put.
            collectionView.panGestureRecognizer.isEnabled = false
            collectionView.panGestureRecognizer.isEnabled = true
        }
        holding = next
        guard next.gesture.verdict != before.verdict || next.gesture.index != before.index else { return }
        if next.gesture.verdict != before.verdict { impact.impactOccurred() } else { selection.selectionChanged() }
        hold(next)
    }

    /// Ends a hold without marking anything.
    @objc private func cancelHold() {
        guard holding != nil else { return }
        endHold()
        press.isEnabled = false
        press.isEnabled = true
    }

    private func endHold() {
        clock?.invalidate()
        clock = nil
        guard holding != nil else { return }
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
        hasMoved = true
        var anchor = middle()
        if let point, let index = collectionView.indexPathForItem(at: point) {
            anchor = (index, CGPoint(x: 0, y: layout.frame(at: index).midY - collectionView.contentOffset.y))
        }
        let layout = makeLayout(next)
        layout.anchor = anchor
        collectionView.setCollectionViewLayout(layout, animated: !UIAccessibility.isReduceMotionEnabled) { [weak self] _ in
            layout.anchor = nil
            self?.refresh()
        }
        if UIAccessibility.isReduceMotionEnabled { layout.anchor = nil }
        refresh()
    }

    // MARK: Scrolling

    /// A finger moves the list, or it still runs on.
    private var isMoving = false

    override func scrollViewWillBeginDragging(_ scrollView: UIScrollView) { isMoving = true; touched(true) }
    override func scrollViewDidScroll(_ scrollView: UIScrollView) { if scrollView.isTracking || scrollView.isDecelerating { hasMoved = true } }
    /// The bars come a moment after the grid, and one may come later. A grid at its top stays there.
    override func scrollViewDidChangeAdjustedContentInset(_ scrollView: UIScrollView) {
        let top = -collectionView.adjustedContentInset.top, wasAtTop = collectionView.contentOffset.y <= restingTop + 1
        restingTop = top
        if wasAtTop, !collectionView.isTracking { collectionView.contentOffset.y = top }
    }
    override func scrollViewDidScrollToTop(_ scrollView: UIScrollView) { hasMoved = true }
    override func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) { if decelerate { waitForRest() } else { rest() } }
    override func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { rest() }

    private func rest() {
        guard isMoving else { return }
        isMoving = false
        touched(false)
    }

    /// A list that gets other tiles while it runs on may stop without a word.
    private func waitForRest() {
        Task { [weak self] in
            while let self, isMoving, collectionView.isDecelerating || collectionView.isTracking { try? await Task.sleep(for: .milliseconds(100)) }
            self?.rest()
        }
    }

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
        ImageLoader.shared.startCaching(covers(indexPaths), side: pixels)
    }

    func collectionView(_ collectionView: UICollectionView, cancelPrefetchingForItemsAt indexPaths: [IndexPath]) {
        ImageLoader.shared.stopCaching(covers(indexPaths), side: pixels)
    }
}

/// The app moves its own frame with the arrow keys. An iPad would also look for something to focus
/// among all the tiles after every bit of scrolling, which took half of the main thread’s time.
private final class TileCollectionView: UICollectionView {
    override var preferredFocusEnvironments: [any UIFocusEnvironment] { [] }
    override var focusItemContainer: (any UIFocusItemContainer)? { nil }
}

/// A long press that also knows when and where the finger came down. A second finger ends it.
final class HoldPress: UILongPressGestureRecognizer {
    /// For tests: the app stands still for a while, this long after a finger came down.
    private static let stall = ProcessInfo.processInfo.environment["POCKET_STALL"].flatMap(Double.init)

    /// In the window.
    private(set) var start = CGPoint.zero
    private(set) var point = CGPoint.zero
    private(set) var downTime: TimeInterval = 0
    /// Where the list stood when the finger came down.
    private(set) var startOffset: CGFloat = 0
    private var finger: UITouch?
    private var samples: [(point: CGPoint, time: TimeInterval)] = []

    /// The places reported since the last call, oldest first.
    func takeSamples() -> [(point: CGPoint, time: TimeInterval)] {
        defer { samples = [] }
        return samples
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        if finger != nil || touches.count > 1 {
            state = state == .possible ? .failed : .cancelled
            return
        }
        let touch = touches.first!
        finger = touch
        start = touch.location(in: nil)
        point = start
        downTime = touch.timestamp
        startOffset = (view as? UIScrollView)?.contentOffset.y ?? 0
        samples = []
        super.touchesBegan(touches, with: event)
        if let stall = Self.stall { DispatchQueue.main.asyncAfter(deadline: .now() + stall) { Thread.sleep(forTimeInterval: 0.8) } }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        if let finger, touches.contains(finger) {
            point = finger.location(in: nil)
            samples += (event.coalescedTouches(for: finger) ?? [finger]).map { ($0.location(in: nil), $0.timestamp - downTime) }
        }
        super.touchesMoved(touches, with: event)
    }

    override func reset() {
        super.reset()
        finger = nil
        samples = []
    }
}
