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
    /// A choice in the hold menu, about the photo that the tile showed as it opened.
    var chose: (Stack, Photo, HoldChoice) -> Void = { _, _, _ in }
    var holding: (Bool) -> Void = { _ in }
    /// The viewer, a sheet or iOS's question is over the grid, or about to be.
    var isCovered = false
    /// Carries a photo between its tile and the viewer.
    weak var flight: Flight?
    /// Tiles whose photo is on that way. They show nothing meanwhile.
    private var lifted: Set<String> = []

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
    /// Where the grid opens in place of its end, after iOS had closed the app. It holds on to that photo until he
    /// moves the grid: pictures that are hidden a moment later put the others in other rows.
    private var was: Whereabouts.Tile?
    /// It was just put there. Its bars still come, and it keeps to that place between them.
    private var isBack = false
    /// The heights of what SwiftUI lays over the grid above and below. It does not tell a controller.
    var bars = UIEdgeInsets.zero { didSet { if bars != oldValue { additionalSafeAreaInsets = bars } } }
    /// How much of its end the open panel covers. The grid stays where it is, and goes that much further.
    var covered: CGFloat = 0 {
        didSet {
            guard covered != oldValue else { return }
            isCovering = true
            collectionView.contentInset.bottom = covered
            isCovering = false
            returnToEnd()
        }
    }
    /// The panel has gone, and the grid had been scrolled as far as it allowed.
    private func returnToEnd() {
        if covered == 0, !collectionView.isTracking, collectionView.contentOffset.y > layout.end { collectionView.setContentOffset(CGPoint(x: 0, y: layout.end), animated: true) }
    }
    private var isCovering = false
    private var size = CGSize.zero
    private let impact = UIImpactFeedbackGenerator(style: .medium)
    private let lightImpact = UIImpactFeedbackGenerator(style: .light)
    private lazy var press = UILongPressGestureRecognizer(target: self, action: #selector(held))
    /// The photo that is held, with Yes, No and Delete above it, and one that is on its way back into its tile.
    private var hold: HoldMenu?
    /// When a tap last closed it.
    private var closed = 0.0
    private weak var landing: HoldMenu?
    /// What the finger came down on: the tile, and the photo it showed then.
    private var pressed: (stack: String, photo: String)?
    /// Where the held picture stands as the viewer's flight takes it over.
    private(set) var handing: (frame: CGRect, image: UIImage?)?
    private var scrolled = 0.0
    private lazy var pointer = UIPointerInteraction(delegate: self)

    init(density: Int, start: Whereabouts.Tile? = nil) {
        self.density = density
        was = start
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
        press.delegate = self
        collectionView.addGestureRecognizer(press)
        // The other button of a mouse or trackpad opens what a hold opens.
        let click = UITapGestureRecognizer(target: self, action: #selector(clicked))
        click.buttonMaskRequired = .secondary
        // A finger has no buttons, and its tap would count as that click.
        click.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]
        collectionView.addGestureRecognizer(click)
        NotificationCenter.default.addObserver(self, selector: #selector(leftTheFront), name: UIApplication.willResignActiveNotification, object: nil)
        collectionView.addGestureRecognizer(UIPinchGestureRecognizer(target: self, action: #selector(pinched)))
        collectionView.addInteraction(pointer)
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
    private var room: CGFloat { collectionView.bounds.height - collectionView.adjustedContentInset.top - collectionView.adjustedContentInset.bottom + covered }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard collectionView.bounds.size != size else { return }
        closeHold(.now)
        // A new window size keeps the reader's place.
        let wasFlying = collectionView.isDecelerating
        endZoom()
        hasMoved = hasMoved || size.width > 0
        size = collectionView.bounds.size
        guard size.width > 0 else { return }
        collectionView.setCollectionViewLayout(makeLayout(), animated: false)
        stopCaching()
        _ = comeBack()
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
        ImageLoader.shared.lookUp(stacks[tilesInView].map { $0.cover(decisions).id })
        collectionView.layoutIfNeeded()
        showDates()
    }

    /// A grid that fits is always at its end, also while a finger pulls it.
    private var isAtEnd: Bool { layout.fits || collectionView.contentOffset.y >= layout.end - 1 }

    /// Finds the photo he was at when iOS closed the app.
    private func comeBack() -> Bool {
        guard let was, let index = index(ofPhoto: was.photo, near: was.date) else { return false }
        reading = (index, was.part)
        (hasMoved, isBack) = (true, true)
        return true
    }

    private func note() {
        was = nil
        let top = collectionView.contentOffset.y + collectionView.adjustedContentInset.top, visible = tilesInView
        guard !isAtEnd, !visible.isEmpty else { return reading = nil }
        // A grid at its top stays there too.
        guard top > 1 else { return reading = (0, .infinity) }
        let index = visible.lowerBound + visible.count / 2
        reading = (index, (layout.frame(at: index).midY - top) / room)
    }

    /// Where that tile belongs on a screen of the present size.
    private var anchor: (index: Int, center: CGFloat)? { reading.map { ($0.index, collectionView.adjustedContentInset.top + $0.part * room) } }

    /// The tile he is reading, to come back to it. Nil at the end.
    var whereabouts: Whereabouts.Tile? {
        if let was { return was }
        guard let reading, reading.index < stacks.count else { return nil }
        let photo = stacks[reading.index].photos[0]
        // At the top the part has no bounds, and a file takes none such.
        return Whereabouts.Tile(photo: photo.id, date: photo.date, part: min(reading.part, 1000))
    }

    /// Putting the grid somewhere ends its flight, and the system may not say so.
    private func landed() {
        DispatchQueue.main.async { [weak self] in
            guard let self, !isPinching, !collectionView.isTracking, !collectionView.isDecelerating else { return }
            rest()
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
        // Other photos wait until the menu has closed, unless the one it is about is gone.
        if let hold, coming != stacks, !coming.contains(where: { $0.photos.contains { $0.id == hold.photo.id } }) { closeHold(.now) }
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
        hold != nil || isPinching || zoom != nil || collectionView.isTracking || collectionView.isDragging || collectionView.isDecelerating || collectionView.isScrollAnimating || marked.map { .now - $0 < Scan.markingPause } == true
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
    private func frameInView(of index: Int) -> CGRect { layout.shownFrame(at: index).offsetBy(dx: 0, dy: -collectionView.contentOffset.y) }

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
        closeHold(.now)
        endZoom()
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
        tilesMoved()
        let before = wasFlying ? [] : tilesBefore()
        stacks = coming
        seen = 0..<0
        stopCaching()
        collectionView.reloadData()
        if comeBack() {
            put(at: anchor)
            glide(from: before)
        } else {
            if case .photo(let id, let date, let center) = place { put(at: index(ofPhoto: id, near: date).map { ($0, center) }) } else { put(at: nil) }
            glide(from: before)
            note()
        }
        if wasFlying { landed() }
    }

    /// The tiles in view, as they look and where they stand now, also halfway to another place.
    private func tilesBefore() -> [(photos: [Photo], frame: CGRect, picture: UIView)] {
        guard view.window != nil else { return [] }
        return collectionView.visibleCells.compactMap { cell in
            guard let index = collectionView.indexPath(for: cell)?.item, index < stacks.count, let picture = cell.snapshotView(afterScreenUpdates: false) else { return nil }
            return (stacks[index].photos, (cell.layer.presentation() ?? cell.layer).frame.offsetBy(dx: 0, dy: -collectionView.contentOffset.y), picture)
        }
    }

    /// Other photos have come. Those that were in view go to their new places, the new ones come and the others fade
    /// where they stood. Where most photos are others, as with another filter, the old ones fade over the new ones.
    private func glide(from before: [(photos: [Photo], frame: CGRect, picture: UIView)]) {
        guard !before.isEmpty else { return }
        let top = collectionView.contentOffset.y
        var places: [String: Int] = [:]
        for (index, tile) in before.enumerated() { for photo in tile.photos { places[photo.id] = index } }
        let now = collectionView.indexPathsForVisibleItems.compactMap { index in
            collectionView.cellForItem(at: index).map { (cell: $0, from: places[stacks[index.item].photos[0].id]) }
        }
        let staying = now.compactMap(\.from), isOther = UIAccessibility.isReduceMotionEnabled || staying.count * 2 < max(now.count, 1)
        let left = isOther ? Set(before.indices) : Set(before.indices).subtracting(staying)
        // Under the blur of the title, which is one of the views of the grid too.
        let highest = isOther ? collectionView.visibleCells.compactMap(collectionView.subviews.firstIndex(of:)).max().map { $0 + 1 } ?? 0 : 0
        for index in left {
            let picture = before[index].picture
            picture.isUserInteractionEnabled = false
            picture.frame = before[index].frame.offsetBy(dx: 0, dy: top)
            if !isOther { picture.layer.zPosition = -1 }
            collectionView.insertSubview(picture, at: highest)
            UIView.animate(withDuration: 0.2, delay: 0, options: .curveEaseOut) { picture.alpha = 0 } completion: { _ in picture.removeFromSuperview() }
        }
        guard !isOther else { return }
        for (cell, from) in now { (cell as? GridCell)?.come(from: from.map { before[$0].frame.offsetBy(dx: 0, dy: top) }) }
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
        cell.isLifted = lifted.contains(stack.id)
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
            guard let self else { return }
            isPassing = false
            isBack = false
            refresh()
            glanceSmaller()
        }
    }

    /// Reads the photos that would come into view with smaller tiles, so that a pinch shows no gray ones. Two steps
    /// ahead, because a quick pinch takes two.
    private func glanceSmaller() {
        let bounds = collectionView.bounds, now = tilesInView
        guard !now.isEmpty else { return }
        var next = density
        for _ in 1...2 {
            guard let smaller = Self.density(after: next, larger: false, width: bounds.width) else { return }
            next = smaller
            let columns = Self.columns(next, width: bounds.width), rows = Int((bounds.height / (bounds.width / CGFloat(columns))).rounded(.up))
            // As many above as below, but a grid near its end or its top stays there.
            let count = min(stacks.count, columns * rows), first = max(0, min(stacks.count - count, now.lowerBound + (now.count - count) / 2))
            // No larger than those tiles need, or hundreds of them would push each other out of memory.
            let side = Int((bounds.width / CGFloat(columns) * traitCollection.displayScale).rounded(.up))
            ImageLoader.shared.glance(stacks[first..<first + count].map { $0.cover(decisions).id }, side: ImageLoader.passing(side))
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

    /// Under the viewer: the tile of the photo he rests on comes into view. What has arrived meanwhile waits,
    /// as it does while a finger is on the grid.
    func keepUp(with id: String) { if coming == stacks { reveal(id, animated: false) } }

    /// Scrolls only if the tile is not already in full view, so that coming back changes nothing.
    /// Says whether the grid is on its way there now.
    @discardableResult func reveal(_ id: String, animated: Bool) -> Bool {
        if coming != stacks { takeIn() }
        guard let index = index(of: id) else { return false }
        let frame = layout.frame(at: index)
        let visible = collectionView.bounds.inset(by: collectionView.adjustedContentInset)
        // Of a whole photo, most is enough: it may be higher than the room between the bars.
        let isInView = layout.columns == 1 ? visible.intersection(frame).height > 0.6 * min(frame.height, visible.height) : visible.contains(frame.insetBy(dx: 0, dy: 1))
        guard !isInView else { return false }
        let animated = animated && !UIAccessibility.isReduceMotionEnabled
        hasMoved = true
        collectionView.scrollToItem(at: IndexPath(item: index, section: 0), at: frame.minY < visible.minY ? .top : .bottom, animated: animated)
        if !animated { note(); showDates() }
        return animated
    }

    /// Shows where something just changed.
    func point(to id: String) {
        pointing = id
        // Where it has to scroll there, the ring waits for the end of that.
        if !reveal(id, animated: true) { flash() }
    }
    private var pointing: String?

    private func flash() {
        guard let id = pointing else { return }
        pointing = nil
        guard let index = index(of: id) else { return }
        (collectionView.cellForItem(at: IndexPath(item: index, section: 0)) as? GridCell)?.flash()
    }

    /// The tile of a photo, or the nearest one before it where the filter leaves that photo out.
    func tile(of id: String, near date: Date) -> String? {
        if coming != stacks { takeIn() }
        return index(ofPhoto: id, near: date).map { stacks[$0].id }
    }

    func frameOnScreen(of id: String) -> CGRect? {
        index(of: id).map { collectionView.convert(layout.frame(at: $0), to: nil) }
    }

    // MARK: For the flight between a tile and the viewer

    private func cell(of id: String) -> GridCell? { index(of: id).flatMap { collectionView.cellForItem(at: IndexPath(item: $0, section: 0)) as? GridCell } }

    /// Where a tile stands in the window and what it shows, if any of it is in view.
    func tileInView(_ id: String) -> (frame: CGRect, image: UIImage?)? {
        guard collectionView.window != nil, let index = index(of: id) else { return nil }
        // As it is shown, which is between two sizes while the tiles change theirs.
        let frame = layout.shownFrame(at: index)
        guard frame.intersects(collectionView.bounds) else { return nil }
        return (collectionView.convert(frame, to: nil), (collectionView.cellForItem(at: IndexPath(item: index, section: 0)) as? GridCell)?.image)
    }

    /// The part of the window that shows tiles: what the bars leave.
    func tileRoom(in view: UIView?) -> CGRect { collectionView.convert(collectionView.bounds.inset(by: collectionView.adjustedContentInset), to: view) }

    /// The tile that a photo is in, whether it is the one on top or not.
    func tile(holding photo: String) -> String? { stacks.first { $0.photos.contains { $0.id == photo } }?.id }

    func lift(_ id: String, _ isLifted: Bool) {
        if isLifted { lifted.insert(id) } else { lifted.remove(id) }
        cell(of: id)?.isLifted = isLifted
    }

    /// VoiceOver goes on at the tile of the photo that was open.
    func focus(_ id: String) {
        guard UIAccessibility.isVoiceOverRunning, let cell = cell(of: id) else { return }
        UIAccessibility.post(notification: .layoutChanged, argument: cell)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        closeHold(.now)
    }

    override func viewWillTransition(to size: CGSize, with coordinator: any UIViewControllerTransitionCoordinator) {
        // A picture on its way would arrive where its tile no longer is.
        flight?.rest()
        closeHold(.now)
        landing?.gridMoved()
        super.viewWillTransition(to: size, with: coordinator)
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
        // As many rows as are in view, less one that stays in sight.
        case .keyboardPageUp: stacks[max(index % layout.columns, index - page)].id
        case .keyboardPageDown: stacks[min(last, index + page)].id
        case .keyboardHome: stacks[0].id
        case .keyboardEnd: stacks[last].id
        default: id
        }
    }

    private var page: Int { max(1, tilesInView.count / layout.columns - 1) * layout.columns }

    // MARK: Touch

    @objc private func tapped(_ tap: UITapGestureRecognizer) {
        // The second half of a double tap that closed the menu is not about the photo behind it.
        guard CACurrentMediaTime() - closed > 0.35 else { return }
        var point = tap.location(in: collectionView)
        point.y -= collectionView.contentOffset.y
        guard let (index, frame) = aim(of: point) else { return }
        let stack = stacks[index]
        if corner(of: frame)?.contains(point) == true {
            impact.impactOccurred(intensity: 0.7)
            // The next one of a row of marks must not be late.
            impact.prepare()
            marked = .now
            // As in Louppe, a shot with one file marked Yes gets the mark on both before a tap clears it.
            let shown = stack.cover(decisions).id
            act(stack, decisions[shown] == nil || decisions.onlyYes(of: shown) != nil ? .yes : .clear)
        } else {
            act(stack, .open)
        }
    }

    /// Where a tap marks: the ring and some room around it. Small tiles have none.
    private func corner(of frame: CGRect) -> CGRect? {
        guard frame.width >= GridCell.smallestMarkable else { return nil }
        let side = layout.columns == 1 ? 72 : max(44, frame.width * 0.42)
        let isMirrored = collectionView.effectiveUserInterfaceLayoutDirection == .rightToLeft
        return CGRect(x: isMirrored ? frame.minX : frame.maxX - side, y: frame.maxY - side, width: side, height: side)
    }

    // MARK: Holding a photo

    /// A finger that rests on a photo lifts it and gets Yes, No and Delete, to slide to in the same touch.
    @objc private func held(_ press: UILongPressGestureRecognizer) {
        switch press.state {
        case .began: if let pressed { open(pressed, finger: press.location(in: nil)) }
        case .changed: hold?.moved(to: press.location(in: nil))
        case .ended:
            guard let hold else { return }
            switch hold.lifted() {
            case .stay: break
            case .close: closeHold()
            case .choose(let choice): choose(choice)
            }
        // A call or a gesture of the system took the finger away: nothing is chosen.
        default: closeHold()
        }
    }

    @objc private func clicked(_ click: UITapGestureRecognizer) {
        var point = click.location(in: collectionView)
        point.y -= collectionView.contentOffset.y
        guard let (index, _) = aim(of: point) else { return }
        open((stacks[index].id, stacks[index].cover(decisions).id), finger: nil)
    }

    private func open(_ pressed: (stack: String, photo: String), finger: CGPoint?) {
        guard hold == nil, !isCovered, !isPinching, zoom == nil, stretched == nil, let index = index(of: pressed.stack) else { return }
        // Only the photo that was under the finger as it came down.
        let stack = stacks[index], cover = stack.cover(decisions)
        guard cover.id == pressed.photo else { return }
        tilesMoved()
        // The light under the pointer would stay on a tile that shows nothing.
        pointer.invalidate()
        let lit = Set([HoldChoice.yes, .no].filter { decisions.isWhole(cover.id, $0 == .yes ? .yes : .no) })
        guard let menu = HoldMenu(stack, showing: cover, lit: lit, finger: finger, in: self) else { return }
        hold = menu
        lightImpact.impactOccurred()
        touched(true)
        holding(true)
    }

    /// Every way out of the menu. A finger that is still down does nothing more: its touch stays with the hold,
    /// which has no menu to tell, and so it scrolls nothing either.
    func closeHold(_ ending: HoldMenu.Ending = .back) {
        guard let menu = hold else { return }
        hold = nil
        if menu.takesTaps { closed = CACurrentMediaTime() }
        if ending == .back { landing = menu }
        menu.end(ending)
        holding(false)
        rest()
        if ending == .now { focus(menu.stack.id) }
    }

    /// Yes, No or Delete for the held photo, if its tile still shows that one.
    func choose(_ choice: HoldChoice) {
        guard let menu = hold else { return }
        closeHold()
        guard let index = index(of: menu.stack.id), stacks[index].cover(decisions).id == menu.photo.id else { return }
        if let decision: Decision = choice == .yes ? .yes : choice == .no ? .no : nil {
            if decisions.isWhole(menu.photo.id, decision) { Touch.cleared() } else if decision == .yes { Touch.yes() } else { Touch.no() }
            marked = .now
        }
        chose(stacks[index], menu.photo, choice)
    }

    /// The held photo goes on to the viewer from where it stands.
    func openHeld() {
        guard let menu = hold else { return }
        guard let index = index(of: menu.stack.id), stacks[index].cover(decisions).id == menu.photo.id else { return closeHold() }
        handing = menu.picture
        closeHold(.handOver)
        act(stacks[index], .open)
        handing = nil
        // No flight took it, with Reduce Motion or a photo that went a moment ago.
        if flight?.isOpening != true { lift(menu.stack.id, false) }
    }

    @objc private func leftTheFront() { closeHold(.now) }

    /// A scroll or other photos: pictures on their way into a tile would arrive where it no longer is.
    private func tilesMoved() {
        flight?.gridMoved()
        landing?.gridMoved()
    }

    /// The fingers are off the grid. Under the open menu it still counts as touched, so that nothing regroups.
    private func rest() { if hold == nil { touched(false) } }

    // MARK: The size of the tiles

    /// The change under way, and how the grid was before, for fingers that go back.
    private var zoom: GridZoom?
    private var origin: (density: Int, layout: GridLayout, top: CGFloat, end: CGFloat)?
    /// What the scale of the fingers was when the tiles had the size they have now.
    private var grip: CGFloat = 1
    /// Beyond the largest and the smallest tiles the grid gives a little and springs back.
    private var stretched: Int?
    private var isPinching = false
    private lazy var spring = Spring { [weak self] in self?.settle($0, isThere: $1) }

    @objc private func pinched(_ pinch: UIPinchGestureRecognizer) {
        // First of all: whatever became of the grid meanwhile, it must scroll again.
        if [.ended, .cancelled, .failed].contains(pinch.state) { return released(pinch) }
        guard !stacks.isEmpty else { return }
        if UIAccessibility.isReduceMotionEnabled {
            guard pinch.state == .changed, pinch.scale > 1.28 || pinch.scale < 0.78 else { return }
            step(larger: pinch.scale > 1, around: pinch.location(in: collectionView))
            return pinch.scale = 1
        }
        switch pinch.state {
        case .began:
            spring.stop()
            isPinching = true
            // Two fingers that move together would scroll as well.
            collectionView.panGestureRecognizer.isEnabled = false
            collectionView.setContentOffset(collectionView.contentOffset, animated: false)
            touched(true)
            grip = pinch.scale / (zoom.map { $0.scale(at: $0.part) } ?? 1)
        case .changed:
            follow(pinch.scale / grip, pinch)
        default: break
        }
    }

    private func released(_ pinch: UIPinchGestureRecognizer) {
        guard isPinching else { return }
        isPinching = false
        collectionView.panGestureRecognizer.isEnabled = true
        if let zoom {
            let speed = pinch.velocity / max(0.01, pinch.scale) / zoom.way
            spring.run(from: zoom.part, to: zoom.part + speed * 0.12 > 0.5 ? 1 : 0, speed: speed)
        } else if let stretched, let now = layout.zoom, now.index == stretched {
            spring.run(from: now.scale - 1, to: 0, speed: 0)
        } else { rest() }
    }

    private func follow(_ scale: CGFloat, _ pinch: UIPinchGestureRecognizer) {
        pass()
        if zoom == nil {
            // Fingers that only rest are never quite still.
            guard stretched != nil || abs(log(scale)) > 0.02 else { return }
            let point = pinch.location(in: collectionView)
            guard let next = Self.density(after: density, larger: scale > 1, width: collectionView.bounds.width) else { return stretch(scale, around: point) }
            letGo()
            start(next, around: point)
        }
        guard let zoom else { return }
        let part = zoom.part(at: scale)
        if part >= 1 {
            // The next step begins with the next move, once these tiles have been on the screen.
            grip *= zoom.scale(at: 1)
            arrive()
        } else if part < 0 { goBack() } else { zoom.show(part) }
    }

    private func stretch(_ scale: CGFloat, around point: CGPoint) {
        guard let index = stretched ?? collectionView.indexPathForItem(at: point)?.item else { return }
        stretched = index
        let own = layout.frame(at: index)
        layout.zoom = GridLayout.Zoom(index: index, scale: 1 + 0.08 * tanh(1.5 * log(scale)), center: CGPoint(x: own.midX, y: own.midY), alpha: 1)
    }

    private func letGo() {
        guard stretched != nil else { return }
        stretched = nil
        layout.zoom = nil
    }

    private func settle(_ value: CGFloat, isThere: Bool) {
        if let zoom {
            zoom.show(value)
            if isThere { if value > 0.5 { arrive() } else { goBack() } }
        } else if stretched != nil {
            layout.zoom?.scale = 1 + value
            if isThere { letGo() }
        }
        if isThere { rest() }
    }

    /// Ends what is under way at once, before the grid gets other photos or another size.
    private func endZoom() {
        guard zoom != nil || stretched != nil else { return }
        spring.stop()
        letGo()
        if zoom != nil { arrive() }
        landed()
    }

    /// The grid has its new size.
    private func arrive() {
        zoom?.end()
        (zoom, origin) = (nil, nil)
        densityChanged(density)
        collectionView.layoutIfNeeded()
        note()
        showDates()
        refresh()
    }

    /// The grid is as it was. It may have been scrolled a little meanwhile.
    private func goBack() {
        guard let zoom, let origin else { return }
        let top = origin.top + collectionView.contentOffset.y - origin.end
        density = origin.density
        zoom.layout.zoom = nil
        collectionView.setCollectionViewLayout(origin.layout, animated: false)
        origin.layout.prepare()
        collectionView.contentOffset.y = max(-collectionView.adjustedContentInset.top, min(top, origin.layout.end))
        collectionView.layoutIfNeeded()
        zoom.end()
        (self.zoom, self.origin) = (nil, nil)
        refresh()
    }

    func step(larger: Bool, around point: CGPoint? = nil) {
        endZoom()
        guard !stacks.isEmpty, let next = Self.density(after: density, larger: larger, width: collectionView.bounds.width) else { return }
        start(next, around: point)
        if UIAccessibility.isReduceMotionEnabled { arrive() } else { spring.run(from: 0, to: 1, speed: 0) }
    }

    /// Changes the tile size around a point, or around the middle of the screen, where a grid at its end stays there.
    private func start(_ next: Int, around point: CGPoint?) {
        // A photo on its way into a tile would arrive where that tile no longer is.
        tilesMoved()
        hasMoved = true
        var anchor = anchor ?? (index: stacks.count - 1, center: -.infinity)
        if let point, let index = collectionView.indexPathForItem(at: point)?.item {
            anchor = (index, layout.frame(at: index).midY - collectionView.contentOffset.y)
        }
        let old = layout, top = collectionView.contentOffset.y, before = density
        density = next
        let new = makeLayout()
        zoom = GridZoom(collectionView, around: anchor.index, to: new) {
            stopCaching()
            pass()
            collectionView.setCollectionViewLayout(new, animated: false)
            new.prepare()
            collectionView.contentOffset.y = new.offset(keeping: anchor)
        }
        origin = (before, old, top, collectionView.contentOffset.y)
        collectionView.layoutIfNeeded()
        refresh()
        if next > before { glanceSmaller() }
    }

    // MARK: Scrolling

    override func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        touched(true)
        pointing = nil
        // The light under the pointer would go along with its photo.
        pointer.invalidate()
    }
    override func scrollViewDidScroll(_ scrollView: UIScrollView) {
        // VoiceOver turns pages without a finger on the grid.
        guard scrollView.isTracking || scrollView.isDragging || scrollView.isDecelerating || scrollView.isScrollAnimating else { return }
        scrolled = CACurrentMediaTime()
        tilesMoved()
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
        guard !isCovering else { return }
        let top = -collectionView.adjustedContentInset.top, wasAtTop = collectionView.contentOffset.y <= restingTop + 1
        restingTop = top
        if isHeld { return takeInAtRest() }
        guard reading != nil else { return takeIn() }
        noticingMoves {
            layout.makeRoom(room)
            if isBack, let anchor { collectionView.contentOffset.y = layout.offset(keeping: anchor) } else if wasAtTop || layout.fits { collectionView.contentOffset.y = top }
        }
        // Not noted, because the bars also change while a phone turns.
        showDates()
    }
    override func scrollViewDidScrollToTop(_ scrollView: UIScrollView) { hasMoved = true; cameToRest() }
    override func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) { if !decelerate { returnToEnd(); rest(); cameToRest() } }
    override func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) { note(); showDates(); flash() }
    override func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { rest(); cameToRest() }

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

extension GridController: UIGestureRecognizerDelegate {
    /// What a hold is about is settled as the finger comes down: the tile it saw there, and the photo that tile shows.
    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        // A second finger makes it something else.
        guard recognizer === press, recognizer.numberOfTouches == 0 else { return true }
        pressed = nil
        // A touch that stops the grid is about the grid.
        guard hold == nil, CACurrentMediaTime() - scrolled > 0.1, !collectionView.isDecelerating else { return false }
        var point = touch.location(in: collectionView)
        point.y -= collectionView.contentOffset.y
        guard let (index, frame) = aim(of: point) else { return false }
        pressed = (stacks[index].id, stacks[index].cover(decisions).id)
        // On the ring, a slow tap is still a tap.
        press.minimumPressDuration = corner(of: frame)?.contains(point) == true ? 0.4 : 0.25
        return true
    }
}

extension GridController: UIPointerInteractionDelegate {
    func pointerInteraction(_ interaction: UIPointerInteraction, regionFor request: UIPointerRegionRequest, defaultRegion: UIPointerRegion) -> UIPointerRegion? {
        guard !collectionView.isDragging, !collectionView.isDecelerating, let index = collectionView.indexPathForItem(at: request.location)?.item else { return nil }
        let frame = layout.frame(at: index), corner = corner(of: frame)
        if let corner, corner.contains(request.location) { return UIPointerRegion(rect: corner, identifier: "ring \(index)") }
        return UIPointerRegion(rect: frame, identifier: "tile \(index)")
    }

    func pointerInteraction(_ interaction: UIPointerInteraction, styleFor region: UIPointerRegion) -> UIPointerStyle? {
        guard let index = collectionView.indexPathForItem(at: CGPoint(x: region.rect.midX, y: region.rect.midY)), let cell = collectionView.cellForItem(at: index) as? GridCell else { return nil }
        return cell.pointer(onRing: (region.identifier?.base as? String)?.hasPrefix("ring") == true)
    }
}

/// The app moves its own frame with the arrow keys. An iPad would also look for something to focus
/// among all the tiles after every bit of scrolling, which took half of the main thread’s time.
private final class TileCollectionView: UICollectionView {
    override var preferredFocusEnvironments: [any UIFocusEnvironment] { [] }
    override var focusItemContainer: (any UIFocusItemContainer)? { nil }
}
