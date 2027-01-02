import UIKit

/// The months of the calendar. A collection view, because thousands of days must scroll without a pause.
final class CalendarController: UICollectionViewController, UICollectionViewDataSourcePrefetching {
    var touched: (Month.Day) -> Void = { _ in }
    var tapped: (Month.Day) -> Void = { _ in }

    private var months: [Month] = [], isWhole = false
    /// What has come while the list was moving. It waits, or it would stop a flick.
    private var coming: (months: [Month], isWhole: Bool)?
    private var waiting: Task<Void, Never>?
    private var chosen: ClosedRange<Date>?
    /// What he is reading: a month in the middle of the page, and which part of its height is there. Nil at the end,
    /// where the page opens and stays. Noted as he scrolls, because after a turn the months are elsewhere already.
    private var reading: (month: Date, part: CGFloat)?
    private struct Space: Equatable { var size = CGSize.zero, insets = UIEdgeInsets.zero }
    private var space = Space()
    private var font = UIFont.systemFont(ofSize: 17)
    /// Counts every change to what the days show. A day carries the number it was last filled in with.
    private var revision = 0

    private let layout = CalendarLayout()
    /// What is under the title as the page comes in. Home has no bar, and iOS blurs the days there only at the end.
    private var curtain: Curtain?

    init() { super.init(collectionViewLayout: layout) }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        collectionView.backgroundColor = .systemBackground
        collectionView.register(DayCell.self, forCellWithReuseIdentifier: "day")
        collectionView.register(MonthView.self, forSupplementaryViewOfKind: CalendarLayout.month, withReuseIdentifier: "month")
        collectionView.prefetchDataSource = self
        collectionView.alwaysBounceVertical = true
        collectionView.allowsFocus = true
        collectionView.accessibilityIdentifier = "calendar"
        fadeTop()
        let curtain = Curtain()
        view.addSubview(curtain)
        self.curtain = curtain
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self, UITraitLegibilityWeight.self]) { (self: Self, _) in self.arrange() }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        curtain?.removeFromSuperview()
        curtain = nil
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        curtain?.frame = CGRect(x: 0, y: 0, width: view.bounds.width, height: view.safeAreaInsets.top + Self.fade)
        let now = Space(size: collectionView.bounds.size, insets: collectionView.adjustedContentInset)
        guard now != space, now.size.width > 0 else { return }
        space = now
        arrange()
    }

    // MARK: Content

    func update(_ months: [Month], isWhole: Bool, chosen: ClosedRange<Date>?) {
        self.chosen = chosen
        if months != self.months || isWhole != self.isWhole { coming = (months, isWhole) } else { coming = nil }
        guard coming != nil else { return refresh() }
        guard isMoving else { return takeIn() }
        refresh()
        // Nothing tells when a finger that only rested is gone, so this looks again and again.
        if waiting == nil {
            waiting = Task { [weak self] in
                while self?.isMoving == true { try? await Task.sleep(for: .milliseconds(50)) }
                self?.waiting = nil
                self?.takeIn()
            }
        }
    }

    private var isMoving: Bool { collectionView.isTracking || collectionView.isDragging || collectionView.isDecelerating || collectionView.isScrollAnimating }

    private func takeIn() {
        guard let coming else { return }
        (months, isWhole, self.coming) = (coming.months, coming.isWhole, nil)
        arrange()
    }

    /// Lays the months out for the page as it is now. What he reads stays where it is.
    private func arrange() {
        guard space.size.width > 0 else { return }
        revision += 1
        layout.set(months, shape, isWhole: isWhole, room: room)
        collectionView.reloadData()
        var y = layout.collectionViewContentSize.height + space.insets.bottom - space.size.height
        if let reading, let index = months.lastIndex(where: { $0.id <= reading.month }) ?? months.indices.first {
            let frame = layout.frames[index]
            y = min(y, frame.minY + reading.part * frame.height - middle)
        }
        collectionView.contentOffset.y = max(-space.insets.top, y)
        collectionView.layoutIfNeeded()
    }

    /// The height between the bars, and how far below the top of the view its middle is.
    private var room: CGFloat { space.size.height - space.insets.top - space.insets.bottom }
    private var middle: CGFloat { space.insets.top + room / 2 }

    private func note() {
        let y = collectionView.contentOffset.y, end = layout.collectionViewContentSize.height + space.insets.bottom - space.size.height
        guard y < end - 1, let row = layout.row(at: y + middle), let first = row.months.first else { return reading = nil }
        reading = (months[first].id, (y + middle - row.top) / layout.frames[first].height)
    }

    /// A month is never narrower than seven days that a finger can hit.
    private var shape: CalendarLayout.Shape {
        var shape = CalendarLayout.Shape()
        let margins = view.safeAreaInsets, scale = traitCollection.displayScale, margin: CGFloat = traitCollection.horizontalSizeClass == .regular ? 20 : 16
        // The same on both sides, also where only one has the camera.
        let side = max(margins.left, margins.right) + margin, width = space.size.width - 2 * side
        shape.columns = HomeCount.columns(in: width, atLeast: 308, spacing: CalendarLayout.Shape.between.width)
        let month = (width - CGFloat(shape.columns - 1) * CalendarLayout.Shape.between.width) / CGFloat(shape.columns)
        shape.side = max(1, ((month - 6 * shape.gap) / 7 * scale).rounded(.down) / scale)
        shape.margin = ((space.size.width - CGFloat(shape.columns) * shape.width - CGFloat(shape.columns - 1) * CalendarLayout.Shape.between.width) / 2 * scale).rounded() / scale
        shape.title = MonthView.titleFont(traitCollection).lineHeight.rounded(.up) + 8
        shape.weekdays = MonthView.weekdayFont(shape.side, traitCollection).lineHeight.rounded(.up) + 6
        font = UIFontMetrics(forTextStyle: .body).scaledFont(for: .systemFont(ofSize: 17, weight: .semibold), maximumPointSize: shape.side * 0.42, compatibleWith: traitCollection)
        return shape
    }

    override func numberOfSections(in collectionView: UICollectionView) -> Int { months.count }
    override func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { months[section].days.count }

    override func collectionView(_ collectionView: UICollectionView, cellForItemAt index: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "day", for: index) as! DayCell
        fill(cell, at: index)
        return cell
    }

    override func collectionView(_ collectionView: UICollectionView, viewForSupplementaryElementOfKind kind: String, at index: IndexPath) -> UICollectionReusableView {
        let view = collectionView.dequeueReusableSupplementaryView(ofKind: kind, withReuseIdentifier: "month", for: index) as! MonthView
        fill(view, at: index)
        return view
    }

    private func fill(_ cell: DayCell, at index: IndexPath) {
        let day = months[index.section].days[index.item]
        cell.tag = revision
        cell.show(day, font: font, side: side, isChosen: chosen?.contains(day.start) == true)
    }

    private func fill(_ view: MonthView, at index: IndexPath) { view.show(months[index.section], layout.shape, chosen) }

    /// Of a picture, in pixels.
    private var side: Int { Int((layout.shape.side * traitCollection.displayScale).rounded(.up)) }

    /// What is in view, after a choice or an edit in Photos.
    private func refresh() {
        revision += 1
        for index in collectionView.indexPathsForVisibleItems { if let cell = collectionView.cellForItem(at: index) as? DayCell { fill(cell, at: index) } }
        for index in collectionView.indexPathsForVisibleSupplementaryElements(ofKind: CalendarLayout.month) {
            if let view = collectionView.supplementaryView(forElementKind: CalendarLayout.month, at: index) as? MonthView { fill(view, at: index) }
        }
    }

    /// The list makes days ready before they scroll into view, and `refresh` does not reach those.
    override func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt index: IndexPath) {
        if cell.tag != revision, let cell = cell as? DayCell { fill(cell, at: index) }
    }

    override func collectionView(_ collectionView: UICollectionView, willDisplaySupplementaryView view: UICollectionReusableView, forElementKind kind: String, at index: IndexPath) {
        if let view = view as? MonthView { fill(view, at: index) }
    }

    func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexes: [IndexPath]) {
        let ids = indexes.map { months[$0.section].days[$0.item].cover }, side = side
        Task {
            await ImageLoader.shared.prepare(ids)
            ImageLoader.shared.glance(ids, side: side)
        }
    }

    // MARK: Touch

    override func collectionView(_ collectionView: UICollectionView, didHighlightItemAt index: IndexPath) { touched(months[index.section].days[index.item]) }

    /// By a finger, a pointer, VoiceOver, or Return on a keyboard.
    override func collectionView(_ collectionView: UICollectionView, didSelectItemAt index: IndexPath) {
        collectionView.deselectItem(at: index, animated: false)
        tapped(months[index.section].days[index.item])
    }

    override func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard isMoving else { return }
        note()
        // What reads photos in the background waits meanwhile.
        Foreground.shared.moved = .now
    }

    override func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { note() }
    override func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) { note() }
    override func scrollViewDidScrollToTop(_ scrollView: UIScrollView) { note() }
}

/// A day with photos: one of its pictures, and its number on it.
private final class DayCell: UICollectionViewCell {
    static let corner: CGFloat = 8
    /// What a chosen day makes a little smaller, so that the band shows around it.
    private let plate = UIView(), picture = UIImageView(), shade = UIImageView(image: DayCell.shadow), number = UILabel()
    private var day: Month.Day?, shown: String?
    private var request: ImageLoader.Request?, finding: Task<Void, Never>?
    private var isChosen = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        plate.backgroundColor = .secondarySystemBackground
        plate.clipsToBounds = true
        plate.layer.cornerCurve = .continuous
        picture.contentMode = .scaleAspectFill
        number.textColor = .white
        number.textAlignment = .center
        for view in [picture, shade, number] { plate.addSubview(view) }
        contentView.addSubview(plate)
        hoverStyle = UIHoverStyle(shape: .rect(cornerRadius: Self.corner))
        isAccessibilityElement = true
        accessibilityIdentifier = "day"
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Darkest in the middle, under the number: white on it has at least 3 to 1 over a white picture.
    private static let shadow = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 64)).image { context in
        let colors = [0.5, 0.42, 0.12].map { UIColor.black.withAlphaComponent($0).cgColor }
        let gradient = CGGradient(colorsSpace: nil, colors: colors as CFArray, locations: [0, 0.45, 1])!, middle = CGPoint(x: 32, y: 32)
        context.cgContext.drawRadialGradient(gradient, startCenter: middle, startRadius: 0, endCenter: middle, endRadius: 40, options: .drawsAfterEndLocation)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let inset: CGFloat = isChosen ? 3 : 0, frame = contentView.bounds.insetBy(dx: inset, dy: inset)
        guard plate.frame != frame else { return }
        plate.frame = frame
        plate.layer.cornerRadius = Self.corner - inset
        for view in [picture, shade, number] { view.frame = plate.bounds }
        focusEffect = UIFocusHaloEffect(roundedRect: bounds, cornerRadius: Self.corner, curve: .continuous)
    }

    override var isHighlighted: Bool { didSet { plate.alpha = isHighlighted ? 0.75 : 1 } }

    override func prepareForReuse() {
        super.prepareForReuse()
        stop()
        (day, shown, picture.image) = (nil, nil, nil)
        picture.layer.removeAllAnimations()
    }

    private func stop() {
        ImageLoader.shared.cancel(request)
        finding?.cancel()
        (request, finding) = (nil, nil)
    }

    func show(_ day: Month.Day, font: UIFont, side: Int, isChosen: Bool) {
        if self.day?.number != day.number { number.text = day.number.formatted() }
        if number.font != font { number.font = font }
        if self.isChosen != isChosen { self.isChosen = isChosen; setNeedsLayout() }
        let isSame = self.day?.cover == day.cover
        self.day = day
        // An edit in Photos keeps the name of a photo.
        let version = "\(day.cover) \(PhotoEdits.shared.count[day.cover, default: 0]) \(side)"
        guard shown != version else { return }
        stop()
        shown = version
        if let ready = ImageLoader.shared.readyTile(day.cover) { picture.image = ready } else if !isSame { picture.image = nil }
        if ImageLoader.shared.isKnown(day.cover) { return load(day.cover, side, version) }
        finding = Task { [weak self] in
            await ImageLoader.shared.find(day.cover)
            guard !Task.isCancelled, let self, shown == version, ImageLoader.shared.isKnown(day.cover) else { return }
            load(day.cover, side, version)
        }
    }

    private func load(_ id: String, _ side: Int, _ version: String) {
        request = ImageLoader.shared.load(id, .tile(side)) { [weak self] image in
            guard let self, shown == version else { return }
            let isFirst = picture.image == nil
            picture.image = image
            guard isFirst, window != nil else { return }
            let turn = CABasicAnimation(keyPath: "opacity")
            (turn.fromValue, turn.duration) = (0, 0.15)
            picture.layer.add(turn, forKey: "come")
        }
    }

    // MARK: VoiceOver

    // Worked out when somebody asks.

    override var accessibilityLabel: String? {
        get { day.map { $0.start.formatted(.dateTime.weekday(.wide).day().month(.wide).year()) + ", " + CardWords.count($0.count) } }
        set {}
    }
    override var accessibilityTraits: UIAccessibilityTraits { get { isChosen ? [.button, .selected] : .button } set {} }
}

/// Under the days of a month: its name, the weekdays, the days without photos, and a band behind the chosen ones.
private final class MonthView: UICollectionReusableView {
    private var month: Month?, shape = CalendarLayout.Shape()
    /// The numbers of the chosen days.
    private var chosen: ClosedRange<Int>?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .systemBackground
        contentMode = .redraw
        isUserInteractionEnabled = false
        isAccessibilityElement = true
        accessibilityTraits = .header
    }

    required init?(coder: NSCoder) { fatalError() }

    static func titleFont(_ traits: UITraitCollection) -> UIFont {
        UIFontMetrics(forTextStyle: .title3).scaledFont(for: .systemFont(ofSize: 20, weight: .bold), compatibleWith: traits)
    }
    static func weekdayFont(_ side: CGFloat, _ traits: UITraitCollection) -> UIFont {
        UIFontMetrics(forTextStyle: .caption1).scaledFont(for: .systemFont(ofSize: 12, weight: .medium), maximumPointSize: side * 0.42, compatibleWith: traits)
    }
    private static func numberFont(_ side: CGFloat, _ traits: UITraitCollection) -> UIFont {
        UIFontMetrics(forTextStyle: .body).scaledFont(for: .systemFont(ofSize: 17), maximumPointSize: side * 0.42, compatibleWith: traits)
    }

    func show(_ month: Month, _ shape: CalendarLayout.Shape, _ days: ClosedRange<Date>?) {
        let calendar = Calendar.current
        var chosen: ClosedRange<Int>?
        if let days, let end = calendar.date(byAdding: .month, value: 1, to: month.id), days.upperBound >= month.id, days.lowerBound < end {
            chosen = (days.lowerBound < month.id ? 1 : calendar.component(.day, from: days.lowerBound))...(days.upperBound >= end ? month.length : calendar.component(.day, from: days.upperBound))
        }
        guard month != self.month || shape != self.shape || chosen != self.chosen else { return }
        (self.month, self.shape, self.chosen) = (month, shape, chosen)
        setNeedsDisplay()
    }

    override var accessibilityLabel: String? { get { month?.id.formatted(.dateTime.month(.wide).year()) } set {} }

    override func draw(_ rect: CGRect) {
        guard let month else { return }
        let isMirrored = effectiveUserInterfaceLayoutDirection == .rightToLeft, side = shape.side
        func mirrored(_ frame: CGRect) -> CGRect { isMirrored ? CGRect(x: bounds.width - frame.maxX, y: frame.minY, width: frame.width, height: frame.height) : frame }
        func write(_ text: String, in frame: CGRect, _ font: UIFont, _ color: UIColor) {
            let text = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color]), size = text.size(), frame = mirrored(frame)
            text.draw(at: CGPoint(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2))
        }
        let title = NSAttributedString(string: month.id.formatted(.dateTime.month(.abbreviated).year()), attributes: [.font: Self.titleFont(traitCollection), .foregroundColor: UIColor.label])
        title.draw(at: CGPoint(x: isMirrored ? bounds.width - title.size().width : 0, y: 0))

        let calendar = Calendar.current, letters = calendar.veryShortStandaloneWeekdaySymbols, small = Self.weekdayFont(side, traitCollection)
        for place in 0..<7 {
            write(letters[(place + calendar.firstWeekday - 1) % 7], in: CGRect(x: CGFloat(place) * (side + shape.gap), y: shape.title, width: side, height: shape.weekdays - 6), small, .quiet)
        }

        if let chosen {
            UIColor.louppeFilledAccent.setFill()
            for week in 0..<month.weeks {
                let first = max(chosen.lowerBound, week * 7 - month.lead + 1), last = min(chosen.upperBound, (week + 1) * 7 - month.lead)
                guard first <= last else { continue }
                let band = shape.frame(of: first, in: month).union(shape.frame(of: last, in: month))
                UIBezierPath(roundedRect: mirrored(band), cornerRadius: DayCell.corner).fill()
            }
        }

        let filled = Set(month.days.map(\.number)), font = Self.numberFont(side, traitCollection)
        for day in 1...month.length where !filled.contains(day) {
            write(day.formatted(), in: shape.frame(of: day, in: month), font, chosen?.contains(day) == true ? .white : .quiet)
        }
    }
}

/// The colour of the page, which fades out at the bottom as the effect of iOS does.
private final class Curtain: UIView {
    override class var layerClass: AnyClass { CAGradientLayer.self }

    override func layoutSubviews() {
        super.layoutSubviews()
        let gradient = layer as! CAGradientLayer, color = UIColor.systemBackground.resolvedColor(with: traitCollection)
        gradient.colors = [color, color, color.withAlphaComponent(0)].map(\.cgColor)
        gradient.locations = [0, 0.6, 1]
    }
}
