import SwiftUI
import UIKit

/// The grid. A collection view, because a pinch needs to know which tile is under the fingers and
/// thousands of tiles must scroll without a pause.
final class GridController: UICollectionViewController, UICollectionViewDataSourcePrefetching {
    /// Tile sides to aim for, largest first. The width decides how many fit, at least two in a row.
    private static let sides: [CGFloat] = [380, 190, 150, 128, 98, 70, 50]
    /// One photo in a row, whole and as wide as the screen.
    static let feed = 0
    /// The steps from there to the smallest tiles, and the one a new user starts at: as in Photos, 3 in a row on
    /// an upright iPhone and 5 on an iPad mini.
    static let densities = 0...sides.count, usualDensity = 3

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
    var datesChanged: (String?) -> Void = { _ in }
    var focusLeft: () -> Void = {}

    private(set) var stacks: [Stack] = []
    /// What the grid is to show. It may have to wait, see `isHeld`.
    private var coming: [Stack] = []
    private var choice: Choice?
    private var decisions = Decisions()
    private(set) var focus: String?
    private(set) var density: Int
    private var onCard: (String) -> GridCell.CardState? = { _ in nil }
    /// Counts every change to what the tiles show. A tile carries the number it was last filled in with.
    private var revision = 0
    /// Where he last scrolled to. Going through the filters and back leads there again, though a filter
    /// with few photos had no such place.
    private var place = Place.end
    private var hasMoved = false
    /// What he is reading: the tile in the middle, and where it stands between the bars, from 0 to 1. Nil at the
    /// end, where the grid opens and stays when its size, its bars or the photos change. It is noted as he
    /// scrolls, because once a window has another size the tiles are elsewhere already.
    private var reading: (index: Int, part: CGFloat)?
    private var restingTop: CGFloat = 0
    /// The heights of what SwiftUI lays over the grid above and below. It does not tell a controller.
    var bars = UIEdgeInsets.zero { didSet { if bars != oldValue { additionalSafeAreaInsets = bars } } }
    private var size = CGSize.zero
    private let impact = UIImpactFeedbackGenerator(style: .medium)

    init(density: Int) {
        self.density = density
        super.init(collectionViewLayout: GridLayout(columns: 3, ratio: { _ in 1 }))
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
        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self]) { (self: Self, _) in self.refresh() }
    }

    override func viewIsAppearing(_ animated: Bool) {
        super.viewIsAppearing(animated)
        // The grid opens with photos under the bar, and the system's gray line has too little contrast over them.
        // SwiftUI takes no color for it.
        navigationController?.navigationBar.standardAppearance.subtitleTextAttributes = [.foregroundColor: UIColor.label]
    }

    private func makeLayout() -> GridLayout {
        let layout = GridLayout(columns: Self.columns(density, width: collectionView.bounds.width)) { [weak self] index in
            guard let self, index < stacks.count else { return 1 }
            // The first shot of a stack, whichever is on top: a mark must not move what lies below.
            return stacks[index].photos[0].aspectRatio
        }
        layout.room = room
        return layout
    }

    /// The height between the bars.
    private var room: CGFloat { collectionView.bounds.height - collectionView.adjustedContentInset.top - collectionView.adjustedContentInset.bottom }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard collectionView.bounds.size != size else { return }
        // A new window size keeps the reader's place.
        let wasFlying = collectionView.isDecelerating
        hasMoved = hasMoved || size.width > 0
        size = collectionView.bounds.size
        guard size.width > 0 else { return }
        collectionView.setCollectionViewLayout(makeLayout(), animated: false)
        stopCaching()
        // Not noted again, so that turning a phone and turning it back leads to the same place.
        put(at: anchor)
        if wasFlying { landed() }
        refresh()
    }

    /// Scrolls to where a tile stands at its place, or to the end. The tiles are made after that, so that none is made for nothing.
    private func put(at anchor: (index: Int, center: CGFloat)?) {
        layout.room = room
        layout.prepare()
        collectionView.contentOffset = CGPoint(x: 0, y: anchor.map(layout.offset(keeping:)) ?? layout.end)
        pass()
        collectionView.layoutIfNeeded()
        showDates()
    }

    /// A grid that fits is always at its end, also while a finger pulls it.
    private var isAtEnd: Bool { layout.fits || collectionView.contentOffset.y >= layout.end - 1 }

    private func note() {
        let top = collectionView.contentOffset.y + collectionView.adjustedContentInset.top, visible = tilesInView
        guard !isAtEnd, !visible.isEmpty else { return reading = nil }
        // A grid at its top stays there too.
        guard top > 1 else { return reading = (0, .infinity) }
        let index = visible.lowerBound + visible.count / 2
        reading = (index, (layout.frame(at: index).midY - top) / room)
    }

    /// Where that tile belongs on a screen of the present size.
    private var anchor: (index: Int, center: CGFloat)? { reading.map { ($0.index, collectionView.adjustedContentInset.top + $0.part * room) } }

    /// Putting the grid somewhere ends its flight, and the system may not say so.
    private func landed() {
        DispatchQueue.main.async { [weak self] in
            guard let self, !collectionView.isTracking, !collectionView.isDecelerating else { return }
            touched(false)
        }
    }

    // MARK: Content

    private enum Place { case end, photo(String, Date, center: CGFloat) }

    /// What he can choose about the photos shown. A change of it shows at once.
    struct Choice: Equatable { var filter = GridFilter(), isGrouped = false }

    func update(stacks new: [Stack], choice: Choice = Choice(), decisions: Decisions, focus: String?, onCard: @escaping (String) -> GridCell.CardState? = { _ in nil }) {
        let focusChanged = focus != self.focus, isChosen = choice != self.choice
        self.onCard = onCard
        self.decisions = decisions
        self.focus = focus
        self.choice = choice
        coming = new
        if coming != stacks, isChosen || !isHeld {
            takeIn()
        } else {
            if coming != stacks { takeInAtRest() }
            // A tile that has not changed is not drawn again.
            refresh()
        }
        if focusChanged, let focus { reveal(focus, animated: true) }
    }

    /// A finger is on the grid, the grid still runs, or a tap has just marked and the next one may follow.
    /// Photos that arrive now would end the flight or put another photo under the finger.
    private var isHeld: Bool {
        collectionView.isTracking || collectionView.isDragging || collectionView.isDecelerating || collectionView.isScrollAnimating || marked.map { .now - $0 < Scan.markingPause } == true
    }
    private var marked: ContinuousClock.Instant?
    private var waiting: Task<Void, Never>?

    /// Nothing tells when a finger that only rested is gone, so this looks again and again.
    private func takeInAtRest() {
        guard waiting == nil else { return }
        waiting = Task { [weak self] in
            while self?.isHeld == true { try? await Task.sleep(for: .milliseconds(50)) }
            self?.waiting = nil
            self?.takeIn()
        }
    }

    /// When the tiles last moved by themselves, and what stood where before. A tap right after that was aimed there.
    private var shifted: (at: ContinuousClock.Instant, from: [(id: String, frame: CGRect)])?

    /// Whatever comes or goes among the tiles in view, the first or the last of them moves.
    private func noticingMoves(_ change: () -> Void) {
        let before = tilesInView.map { (id: stacks[$0].photos[0].id, frame: frameInView(of: $0)) }
        change()
        let haveMoved = [before.first, before.last].compactMap(\.self).contains { id, frame in
            guard let now = index(ofFirst: id).map(frameInView) else { return true }
            return abs(now.midX - frame.midX) > 4 || abs(now.midY - frame.midY) > 4
        }
        if haveMoved { shifted = (.now, before) }
    }

    private func index(ofFirst photo: String) -> Int? { stacks.lastIndex { $0.photos[0].id == photo } }
    private func frameInView(of index: Int) -> CGRect { layout.frame(at: index).offsetBy(dx: 0, dy: -collectionView.contentOffset.y) }

    /// The tile that a tap means, and where he saw it.
    private func aim(of point: CGPoint) -> (index: Int, frame: CGRect)? {
        if let shifted, .now - shifted.at < .milliseconds(350) {
            guard let seen = shifted.from.first(where: { $0.frame.contains(point) }), let index = index(ofFirst: seen.id) else { return nil }
            return (index, seen.frame)
        }
        let inGrid = CGPoint(x: point.x, y: point.y + collectionView.contentOffset.y)
        return collectionView.indexPathForItem(at: inGrid).map { ($0.item, frameInView(of: $0.item)) }
    }

    /// Shows what has come: other photos, or other heights of the bars.
    private func takeIn() { noticingMoves(takeInNow) }

    private func takeInNow() {
        guard coming != stacks else {
            layout.makeRoom(room)
            if reading == nil { collectionView.contentOffset.y = layout.end }
            return
        }
        // A filter, or what arrives, changes what lies above. Hold on to the first photo in view. A few photos
        // that all fit have no place, and the one he had before them stays.
        if hasMoved, !layout.fits { place = placeInView() }
        hasMoved = false
        let wasFlying = collectionView.isDecelerating
        stacks = coming
        seen = 0..<0
        stopCaching()
        collectionView.reloadData()
        if case .photo(let id, let date, let center) = place { put(at: index(ofPhoto: id, near: date).map { ($0, center) }) } else { put(at: nil) }
        note()
        if wasFlying { landed() }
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
        guard cell.tag != revision, let cell = cell as? GridCell, indexPath.item < stacks.count else { return }
        configure(cell, at: indexPath)
    }

    private func configure(_ cell: GridCell, at index: IndexPath) {
        cell.tag = revision
        let stack = stacks[index.item]
        let cover = stack.cover(decisions).id
        cell.show(stack, decisions: decisions, size: isPassing && !CardPhoto.isOnCard(cover) ? passingSize : pictureSize, isWhole: layout.columns == 1, isFocused: stack.id == focus, card: onCard(cover))
        cell.perform = { [weak self] in self?.act(stack, $0) }
    }

    /// A photo as wide as the screen is the picture that the viewer opens with.
    private var pictureSize: ImageLoader.Size { layout.columns == 1 ? .preview : .tile(side) }
    private var side: Int { Int((collectionView.bounds.width / CGFloat(layout.columns) * traitCollection.displayScale).rounded(.up)) }

    /// What is read ahead, and shown while the grid moves and as it opens. The full size follows at rest.
    private var passingSize: ImageLoader.Size { layout.columns == 1 ? .preview : .tile(ImageLoader.passing(side)) }
    private var isPassing = false

    private func pass() {
        Foreground.shared.moved = .now
        guard !isPassing else { return }
        isPassing = true
        Task { [weak self] in
            await Foreground.shared.waitForRest()
            self?.isPassing = false
            self?.refresh()
        }
    }

    func index(of id: String) -> Int? { stacks.firstIndex { $0.id == id } }

    /// The tile now holding a photo, or the nearest one in time if the photo is hidden.
    private func index(ofPhoto id: String, near date: Date) -> Int? {
        if let exact = stacks.firstIndex(where: { $0.photos.contains { $0.id == id } }) { return exact }
        // Where RAW and JPEG were put together or apart, the same photo has another name.
        if CardPhoto.isOnCard(id) {
            let shot = CardPhoto.shot(of: id)
            if let same = stacks.firstIndex(where: { $0.photos.contains { CardPhoto.shot(of: $0.id) == shot } }) { return same }
        }
        return stacks.lastIndex { $0.date <= date } ?? (stacks.isEmpty ? nil : 0)
    }

    /// The tiles between the bars. One of which only a line shows does not count.
    private var tilesInView: Range<Int> {
        let top = collectionView.contentOffset.y
        return layout.tiles(from: top + collectionView.adjustedContentInset.top + 2, to: top + collectionView.bounds.height - collectionView.adjustedContentInset.bottom - 2)
    }

    private func placeInView() -> Place {
        let top = collectionView.contentOffset.y + collectionView.adjustedContentInset.top
        let visible = tilesInView
        guard !isAtEnd, let first = visible.first(where: { layout.frame(at: $0).midY >= top }) ?? visible.last else { return .end }
        let cover = stacks[first].photos[0]
        return .photo(cover.id, cover.date, center: layout.frame(at: first).midY - collectionView.contentOffset.y)
    }

    /// The photos that the line under the title was last told about, and their first and last day.
    private var seen = 0..<0
    private var seenDays: ClosedRange<Int>?

    /// The line says the days of the photos in view, and at the end what it says about all of them. It is
    /// told only when its words change.
    private func showDates() {
        let now = isAtEnd ? 0..<0 : tilesInView
        guard now != seen || now.isEmpty else { return }
        seen = now
        let numbers = stacks[now].map { $0.photos[0].day }, days = numbers.min().map { $0...numbers.max()! }
        guard days != seenDays else { return }
        seenDays = days
        datesChanged(days.map(GridTitle.dates))
    }

    /// Scrolls only if the tile is not already in full view, so that coming back changes nothing.
    func reveal(_ id: String, animated: Bool) {
        if coming != stacks { takeIn() }
        guard let index = index(of: id) else { return }
        let frame = layout.frame(at: index)
        let visible = collectionView.bounds.inset(by: collectionView.adjustedContentInset)
        // Of a whole photo, most is enough: it may be higher than the room between the bars.
        let isInView = layout.columns == 1 ? visible.intersection(frame).height > 0.6 * min(frame.height, visible.height) : visible.contains(frame.insetBy(dx: 0, dy: 1))
        guard !isInView else { return }
        let animated = animated && !UIAccessibility.isReduceMotionEnabled
        hasMoved = true
        collectionView.scrollToItem(at: IndexPath(item: index, section: 0), at: frame.minY < visible.minY ? .top : .bottom, animated: animated)
        if !animated { note(); showDates() }
    }

    /// Shows where something just changed.
    func point(to id: String) {
        reveal(id, animated: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self, let index = index(of: id) else { return }
            (collectionView.cellForItem(at: IndexPath(item: index, section: 0)) as? GridCell)?.flash()
        }
    }

    /// The tile of a photo, or the nearest one before it where the filter leaves that photo out.
    func tile(of id: String, near date: Date) -> String? {
        if coming != stacks { takeIn() }
        return index(ofPhoto: id, near: date).map { stacks[$0].id }
    }

    func frameOnScreen(of id: String) -> CGRect? {
        index(of: id).map { collectionView.convert(layout.frame(at: $0), to: nil) }
    }

    /// The tile an arrow key leads to. The first key starts at the newest photo in view, because a grid is
    /// read from its end, and at the first one where all of them are in view.
    func neighbour(of id: String?, _ direction: UIKeyboardHIDUsage) -> String? {
        guard let id, let index = index(of: id) else {
            let visible = collectionView.bounds.inset(by: collectionView.adjustedContentInset)
            let whole = tilesInView.filter { visible.contains(layout.frame(at: $0).insetBy(dx: 0, dy: 1)) }
            // Of high photos, often none is in full view.
            return ((layout.fits ? whole.first : whole.last) ?? tilesInView.last).map { stacks[$0].id }
        }
        let last = stacks.count - 1, row = layout.row(of: index)
        return switch direction {
        case .keyboardLeftArrow: stacks[max(0, index - 1)].id
        case .keyboardRightArrow: stacks[min(last, index + 1)].id
        case .keyboardUpArrow where row > 0: stacks[max(0, index - layout.columns)].id
        case .keyboardDownArrow where row < layout.row(of: last): stacks[min(last, index + layout.columns)].id
        default: id
        }
    }

    // MARK: Touch

    @objc private func tapped(_ tap: UITapGestureRecognizer) {
        var point = tap.location(in: collectionView)
        point.y -= collectionView.contentOffset.y
        guard let (index, frame) = aim(of: point) else { return }
        let stack = stacks[index]
        let corner = layout.columns == 1 ? 72 : max(44, frame.width * 0.42)
        let fromEdge = collectionView.effectiveUserInterfaceLayoutDirection == .rightToLeft ? point.x - frame.minX : frame.maxX - point.x
        if frame.width >= GridCell.smallestMarkable, fromEdge < corner, frame.maxY - point.y < corner {
            impact.impactOccurred(intensity: 0.7)
            marked = .now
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
        act(stacks[index.item], .open)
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

    /// Changes the tile size around a point, or around the middle of the screen, where a grid at its end stays there.
    private func setDensity(_ next: Int, around point: CGPoint?) {
        density = next
        densityChanged(next)
        hasMoved = true
        var anchor = anchor ?? (index: max(0, stacks.count - 1), center: -.infinity)
        if let point, let index = collectionView.indexPathForItem(at: point)?.item {
            anchor = (index, layout.frame(at: index).midY - collectionView.contentOffset.y)
        }
        let layout = makeLayout()
        layout.anchor = anchor
        stopCaching()
        pass()
        func finish() { layout.anchor = nil; note(); showDates() }
        collectionView.setCollectionViewLayout(layout, animated: !UIAccessibility.isReduceMotionEnabled) { [weak self] _ in
            finish()
            self?.refresh()
        }
        if UIAccessibility.isReduceMotionEnabled { finish() }
        refresh()
    }

    // MARK: Scrolling

    override func scrollViewWillBeginDragging(_ scrollView: UIScrollView) { touched(true) }
    override func scrollViewDidScroll(_ scrollView: UIScrollView) {
        // VoiceOver turns pages without a finger on the grid.
        guard scrollView.isTracking || scrollView.isDragging || scrollView.isDecelerating || scrollView.isScrollAnimating else { return }
        hasMoved = true
        pass()
        note()
        showDates()
    }
    /// The keyboard's frame does not stay behind when he scrolls away from it. A key would mark a photo out of sight.
    private func cameToRest() {
        note()
        showDates()
        guard let focus, let index = index(of: focus), !collectionView.bounds.inset(by: collectionView.adjustedContentInset).intersects(layout.frame(at: index)) else { return }
        focusLeft()
    }
    /// The bars come a moment after the grid, and one may come later. A grid at its end stays there, and one at its top too.
    override func scrollViewDidChangeAdjustedContentInset(_ scrollView: UIScrollView) {
        let top = -collectionView.adjustedContentInset.top, wasAtTop = collectionView.contentOffset.y <= restingTop + 1
        restingTop = top
        if isHeld { return takeInAtRest() }
        guard reading != nil else { return takeIn() }
        noticingMoves {
            layout.makeRoom(room)
            if wasAtTop || layout.fits { collectionView.contentOffset.y = top }
        }
        // Not noted, because the bars also change while a phone turns.
        showDates()
    }
    override func scrollViewDidScrollToTop(_ scrollView: UIScrollView) { hasMoved = true; cameToRest() }
    override func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) { if !decelerate { touched(false); cameToRest() } }
    override func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) { note(); showDates() }
    override func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { touched(false); cameToRest() }

    // MARK: Data source

    override func numberOfSections(in collectionView: UICollectionView) -> Int { 1 }
    override func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { stacks.count }

    override func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "tile", for: indexPath) as! GridCell
        configure(cell, at: indexPath)
        return cell
    }

    private func covers(_ indexPaths: [IndexPath]) -> [String] {
        indexPaths.compactMap { $0.item < stacks.count ? stacks[$0.item].cover(decisions).id : nil }
    }

    func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
        ImageLoader.shared.startCaching(covers(indexPaths), passingSize)
    }

    func collectionView(_ collectionView: UICollectionView, cancelPrefetchingForItemsAt indexPaths: [IndexPath]) {
        ImageLoader.shared.stopCaching(covers(indexPaths), passingSize)
    }

    /// Photos that have been in view and are not any more. The list only says which ones it will not show
    /// after all, so what was read ahead and shown would be kept for the whole length of a trip.
    private var passed: [String] = []

    override func collectionView(_ collectionView: UICollectionView, didEndDisplaying cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        passed += covers([indexPath])
        // Of whole photos each counts, and of tiles a few rows do.
        guard passed.count >= (layout.columns == 1 ? 1 : 24) else { return }
        ImageLoader.shared.stopCaching(passed, passingSize)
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
