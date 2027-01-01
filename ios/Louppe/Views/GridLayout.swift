import UIKit

/// Square tiles in rows without a break, or whole photos one below the other where there is one column. It
/// is worked out by arithmetic, so a jump to any place in a very long library costs the same as staying put.
final class GridLayout: UICollectionViewLayout {
    let columns: Int
    /// The height between the bars. Photos that all fit there stand from the first place on.
    var room: CGFloat = 0

    /// While the tiles change size: how large they are now, as a part of their size here, and where the tile under the
    /// fingers stands. The others keep their places around it. Only the drawing changes, `frame(at:)` does not.
    struct Zoom: Equatable { var index: Int, scale: CGFloat, center: CGPoint, alpha: CGFloat, isBelow = false }
    var zoom: Zoom? { didSet { if zoom != oldValue { invalidateLayout() } } }

    /// Width by height of the photo on a tile. Only a single column asks: there each photo has its own shape.
    let ratio: (Int) -> CGFloat

    static let gap: CGFloat = 1.5
    /// Between whole photos, which have no common edge to line up at.
    static let feedGap: CGFloat = 10
    /// Of a single column: where each photo starts, and at last where the next would.
    private var tops: [CGFloat] = []
    private var isFeed: Bool { columns == 1 }
    private var side: CGFloat = 0
    private var tallest: CGFloat = 0
    private var count = 0
    /// The empty places before the first photo. The rows line up on the newest one: the last row is full.
    private var shift = 0
    private var height: CGFloat = 0
    private var isWorkedOut = false

    init(columns: Int, ratio: @escaping (Int) -> CGFloat) {
        self.columns = columns
        self.ratio = ratio
        super.init()
    }

    required init?(coder: NSCoder) { fatalError() }

    private var isRightToLeft: Bool { collectionView?.effectiveUserInterfaceLayoutDirection == .rightToLeft }

    override func prepare() {
        // A zoom asks again for every frame, and the rows are the same.
        guard let collectionView, zoom == nil || !isWorkedOut else { return }
        isWorkedOut = zoom != nil
        side = (collectionView.bounds.width - Self.gap * CGFloat(columns - 1)) / CGFloat(columns)
        tallest = 0.85 * collectionView.bounds.height
        count = collectionView.numberOfSections == 0 ? 0 : collectionView.numberOfItems(inSection: 0)
        if isFeed {
            var top: CGFloat = 0
            tops = [0] + (0..<count).map { top += size(at: $0).height + Self.feedGap; return top }
            height = max(0, top - Self.feedGap)
        } else {
            let rows = (count + columns - 1) / columns
            height = max(0, CGFloat(rows) * (side + Self.gap) - Self.gap)
            shift = fits ? 0 : rows * columns - count
        }
    }

    var fits: Bool { height <= room }

    /// The bars have changed. The tiles move only if all of them fit now, or no longer do.
    func makeRoom(_ new: CGFloat) {
        let did = fits
        room = new
        guard fits != did else { return }
        invalidateLayout()
        prepare()
    }

    /// As wide as the screen, unless that would make the photo higher than the screen.
    private func size(at index: Int) -> CGSize {
        let ratio = max(0.1, ratio(index))
        let height = max(60, min(side / ratio, tallest)).rounded()
        return CGSize(width: min(side, (height * ratio).rounded()), height: height)
    }

    override var collectionViewContentSize: CGSize { CGSize(width: collectionView?.bounds.width ?? 0, height: height) }

    func row(of index: Int) -> Int { (index + shift) / columns }

    func frame(at index: Int) -> CGRect {
        guard index < count else { return .zero }
        if isFeed {
            let size = size(at: index)
            return CGRect(origin: CGPoint(x: ((side - size.width) / 2).rounded(), y: tops[index]), size: size)
        }
        var column = (index + shift) % columns
        if isRightToLeft { column = columns - 1 - column }
        return CGRect(x: CGFloat(column) * (side + Self.gap), y: CGFloat(row(of: index)) * (side + Self.gap), width: side, height: side)
    }

    /// The tiles that reach into a part of the height.
    func tiles(from top: CGFloat, to bottom: CGFloat) -> Range<Int> {
        guard side > 0, count > 0, bottom > top else { return 0..<0 }
        if isFeed {
            let first = max(0, photos(above: top) - 1)
            return first..<max(first, photos(above: bottom))
        }
        let first = max(0, Int(top / (side + Self.gap)) * columns - shift)
        let last = min(count, (Int(max(0, bottom) / (side + Self.gap)) + 1) * columns - shift)
        return min(first, count)..<max(min(first, count), last)
    }

    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        // Which tiles reach into it at their full size.
        func full(_ y: CGFloat) -> CGFloat { zoom.map { frame(at: $0.index).midY + (y - $0.center.y) / $0.scale } ?? y }
        return tiles(from: full(rect.minY), to: full(rect.maxY)).map { layoutAttributesForItem(at: IndexPath(item: $0, section: 0))! }
    }

    /// How many photos of a single column start above a height, by halving, as there may be thousands.
    private func photos(above y: CGFloat) -> Int {
        var low = 0, high = count
        while low < high {
            let middle = (low + high) / 2
            if tops[middle] < y { low = middle + 1 } else { high = middle }
        }
        return low
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        let attributes = UICollectionViewLayoutAttributes(forCellWith: indexPath)
        let own = frame(at: indexPath.item)
        attributes.frame = own
        if let zoom {
            let middle = frame(at: zoom.index)
            attributes.center = CGPoint(x: zoom.center.x + (own.midX - middle.midX) * zoom.scale, y: zoom.center.y + (own.midY - middle.midY) * zoom.scale)
            attributes.transform = CGAffineTransform(scaleX: zoom.scale, y: zoom.scale)
            attributes.alpha = zoom.alpha
            attributes.zIndex = zoom.isBelow ? -1 : 0
        }
        return attributes
    }

    /// The tile as it is drawn now.
    func shownFrame(at index: Int) -> CGRect { zoom == nil ? frame(at: index) : layoutAttributesForItem(at: IndexPath(item: index, section: 0))!.frame }

    /// How high the whole picture of a photo is drawn, of which a square shows the middle.
    func pictureHeight(at index: Int) -> CGFloat { isFeed ? size(at: index).height : side / min(1, max(0.1, ratio(index))) }

    override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool {
        newBounds.width != collectionView?.bounds.width || isFeed && newBounds.height != collectionView?.bounds.height
    }

    /// Where the grid ends: the newest photo stands above the lower bar. Where everything fits, that is the top.
    var end: CGFloat {
        guard let collectionView else { return 0 }
        var insets = collectionView.adjustedContentInset
        // The open panel covers the end without moving it.
        insets.bottom -= collectionView.contentInset.bottom
        return max(-insets.top, height + insets.bottom - collectionView.bounds.height)
    }

    /// Where to scroll so that the anchor stays put, within the ends of the content.
    func offset(keeping anchor: (index: Int, center: CGFloat)) -> CGFloat {
        max(-(collectionView?.adjustedContentInset.top ?? 0), min(frame(at: anchor.index).midY - anchor.center, end))
    }
}
