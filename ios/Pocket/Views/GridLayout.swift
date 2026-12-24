import UIKit

/// Square tiles under a heading for each day. It is worked out by arithmetic, so a jump to any
/// place in a very long library costs the same as staying put.
final class GridLayout: UICollectionViewLayout {
    let columns: Int
    var headerHeight: CGFloat
    /// Room above the first heading.
    var firstExtra: CGFloat = 0
    /// The tile that must stay where it is while the layout changes, and its place on screen.
    var anchor: (index: IndexPath, center: CGPoint)?

    static let gap: CGFloat = 2
    private var side: CGFloat = 0
    private var origins: [CGFloat] = []
    private var counts: [Int] = []
    private var height: CGFloat = 0

    init(columns: Int, headerHeight: CGFloat, firstExtra: CGFloat = 0) {
        self.columns = columns
        self.firstExtra = firstExtra
        self.headerHeight = headerHeight
        super.init()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func headerHeight(of section: Int) -> CGFloat { section == 0 ? headerHeight + firstExtra : headerHeight }

    private var isRightToLeft: Bool { collectionView?.effectiveUserInterfaceLayoutDirection == .rightToLeft }

    override func prepare() {
        guard let collectionView else { return }
        side = (collectionView.bounds.width - Self.gap * CGFloat(columns - 1)) / CGFloat(columns)
        origins = []; counts = []; height = 0
        for section in 0..<collectionView.numberOfSections {
            origins.append(height)
            let count = collectionView.numberOfItems(inSection: section)
            counts.append(count)
            let rows = CGFloat((count + columns - 1) / columns)
            height += headerHeight(of: section) + rows * (side + Self.gap)
        }
    }

    override var collectionViewContentSize: CGSize { CGSize(width: collectionView?.bounds.width ?? 0, height: height) }

    func frame(at index: IndexPath) -> CGRect {
        guard index.section < origins.count else { return .zero }
        var column = index.item % columns
        if isRightToLeft { column = columns - 1 - column }
        return CGRect(x: CGFloat(column) * (side + Self.gap),
                      y: origins[index.section] + headerHeight(of: index.section) + CGFloat(index.item / columns) * (side + Self.gap), width: side, height: side)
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
            let top = origins[section] + headerHeight(of: section)
            let first = max(0, Int((rect.minY - top) / (side + Self.gap))) * columns
            let last = min(counts[section], (max(0, Int((rect.maxY - top) / (side + Self.gap))) + 1) * columns)
            for item in first..<max(first, last) { result.append(layoutAttributesForItem(at: IndexPath(item: item, section: section))!) }
            section += 1
        }
        return result
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        let attributes = UICollectionViewLayoutAttributes(forCellWith: indexPath)
        attributes.frame = frame(at: indexPath)
        return attributes
    }

    override func layoutAttributesForSupplementaryView(ofKind kind: String, at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        guard indexPath.section < origins.count else { return nil }
        let attributes = UICollectionViewLayoutAttributes(forSupplementaryViewOfKind: kind, with: indexPath)
        attributes.frame = CGRect(x: 0, y: origins[indexPath.section], width: collectionView?.bounds.width ?? 0, height: headerHeight(of: indexPath.section))
        return attributes
    }

    override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool {
        newBounds.width != collectionView?.bounds.width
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
