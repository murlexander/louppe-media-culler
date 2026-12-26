import UIKit

/// Square tiles under a heading for each day, or whole photos one below the other where there is one
/// column. It is worked out by arithmetic, so a jump to any place in a very long library costs the
/// same as staying put.
final class GridLayout: UICollectionViewLayout {
    let columns: Int
    var headerHeight: CGFloat
    /// The tile that must stay where it is while the layout changes, and its place on screen.
    var anchor: (index: IndexPath, center: CGPoint)?

    /// Width by height of the photo on a tile. Only a single column asks: there each photo has its own shape.
    let ratio: (IndexPath) -> CGFloat

    static let gap: CGFloat = 2
    /// Between whole photos, which have no common edge to line up at.
    static let feedGap: CGFloat = 10
    /// Of a single column, for each day: where each photo starts below the heading, and at last where the next would.
    private var tops: [[CGFloat]] = []
    private var isFeed: Bool { columns == 1 }
    private var side: CGFloat = 0
    private var tallest: CGFloat = 0
    private var origins: [CGFloat] = []
    private var counts: [Int] = []
    private var height: CGFloat = 0

    init(columns: Int, headerHeight: CGFloat, ratio: @escaping (IndexPath) -> CGFloat) {
        self.columns = columns
        self.ratio = ratio
        self.headerHeight = headerHeight
        super.init()
    }

    required init?(coder: NSCoder) { fatalError() }

    private var isRightToLeft: Bool { collectionView?.effectiveUserInterfaceLayoutDirection == .rightToLeft }

    override func prepare() {
        guard let collectionView else { return }
        side = (collectionView.bounds.width - Self.gap * CGFloat(columns - 1)) / CGFloat(columns)
        tallest = 0.85 * collectionView.bounds.height
        origins = []; counts = []; tops = []; height = 0
        for section in 0..<collectionView.numberOfSections {
            origins.append(height)
            let count = collectionView.numberOfItems(inSection: section)
            counts.append(count)
            if isFeed {
                var top: CGFloat = 0
                tops.append([0] + (0..<count).map { item in
                    top += size(at: IndexPath(item: item, section: section)).height + Self.feedGap
                    return top
                })
                height += headerHeight + top
                continue
            }
            let rows = CGFloat((count + columns - 1) / columns)
            height += headerHeight + rows * (side + Self.gap)
        }
    }

    /// As wide as the screen, unless that would make the photo higher than the screen.
    private func size(at index: IndexPath) -> CGSize {
        let ratio = max(0.1, ratio(index))
        let height = max(60, min(side / ratio, tallest)).rounded()
        return CGSize(width: min(side, (height * ratio).rounded()), height: height)
    }

    override var collectionViewContentSize: CGSize { CGSize(width: collectionView?.bounds.width ?? 0, height: height) }

    func frame(at index: IndexPath) -> CGRect {
        guard index.section < origins.count else { return .zero }
        if isFeed {
            guard index.item < counts[index.section] else { return .zero }
            let size = size(at: index)
            return CGRect(origin: CGPoint(x: ((side - size.width) / 2).rounded(), y: origins[index.section] + headerHeight + tops[index.section][index.item]), size: size)
        }
        var column = index.item % columns
        if isRightToLeft { column = columns - 1 - column }
        return CGRect(x: CGFloat(column) * (side + Self.gap),
                      y: origins[index.section] + headerHeight + CGFloat(index.item / columns) * (side + Self.gap), width: side, height: side)
    }

    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        guard side > 0 else { return [] }
        var result: [UICollectionViewLayoutAttributes] = []
        var section = max(0, (origins.firstIndex { $0 > rect.minY } ?? origins.count) - 1)
        while section < origins.count, origins[section] < rect.maxY {
            let header = IndexPath(item: 0, section: section)
            if let attributes = layoutAttributesForSupplementaryView(ofKind: UICollectionView.elementKindSectionHeader, at: header), attributes.frame.intersects(rect) {
                result.append(attributes)
            }
            let top = origins[section] + headerHeight
            let first = isFeed ? max(0, photos(in: section, above: rect.minY - top) - 1) : max(0, Int((rect.minY - top) / (side + Self.gap))) * columns
            let last = min(counts[section], isFeed ? photos(in: section, above: rect.maxY - top) : (max(0, Int((rect.maxY - top) / (side + Self.gap))) + 1) * columns)
            for item in first..<max(first, last) { result.append(layoutAttributesForItem(at: IndexPath(item: item, section: section))!) }
            section += 1
        }
        return result
    }

    /// How many photos of a single column start above a height, by halving, as a day may have thousands.
    private func photos(in section: Int, above y: CGFloat) -> Int {
        var low = 0, high = counts[section]
        while low < high {
            let middle = (low + high) / 2
            if tops[section][middle] < y { low = middle + 1 } else { high = middle }
        }
        return low
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        let attributes = UICollectionViewLayoutAttributes(forCellWith: indexPath)
        attributes.frame = frame(at: indexPath)
        return attributes
    }

    override func layoutAttributesForSupplementaryView(ofKind kind: String, at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        guard indexPath.section < origins.count else { return nil }
        let attributes = UICollectionViewLayoutAttributes(forSupplementaryViewOfKind: kind, with: indexPath)
        attributes.frame = CGRect(x: 0, y: origins[indexPath.section], width: collectionView?.bounds.width ?? 0, height: headerHeight)
        return attributes
    }

    override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool {
        newBounds.width != collectionView?.bounds.width || isFeed && newBounds.height != collectionView?.bounds.height
    }

    /// Where to scroll so that the anchor stays put, within the ends of the content.
    func offset(keeping anchor: (index: IndexPath, center: CGPoint)) -> CGPoint {
        guard let collectionView else { return .zero }
        let insets = collectionView.adjustedContentInset
        let wanted = frame(at: anchor.index).midY - anchor.center.y
        return CGPoint(x: 0, y: max(-insets.top, min(wanted, height + insets.bottom - collectionView.bounds.height)))
    }

    override func targetContentOffset(forProposedContentOffset proposed: CGPoint) -> CGPoint {
        anchor.map(offset(keeping:)) ?? proposed
    }
}
