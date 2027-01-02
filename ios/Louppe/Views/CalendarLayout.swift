import UIKit

/// Months under each other, and side by side where there is room. Worked out by arithmetic, so that fifteen years
/// cost no more than one. Each month is a view that draws its name and its days without photos, and the days with
/// photos lie on it.
final class CalendarLayout: UICollectionViewLayout {
    /// The sizes that every month has in common.
    struct Shape: Equatable {
        var columns = 1
        /// Of a day, and between two of them.
        var side: CGFloat = 0, gap: CGFloat = 4
        /// The lines of the name and of the weekdays.
        var title: CGFloat = 0, weekdays: CGFloat = 0
        var margin: CGFloat = 0

        static let between = CGSize(width: 28, height: 32)
        var width: CGFloat { 7 * side + 6 * gap }
        func height(_ month: Month) -> CGFloat { title + weekdays + CGFloat(month.weeks) * (side + gap) - gap }

        /// Where a day stands in its month, from left to right.
        func frame(of day: Int, in month: Month) -> CGRect {
            let place = month.lead + day - 1
            return CGRect(x: CGFloat(place % 7) * (side + gap), y: title + weekdays + CGFloat(place / 7) * (side + gap), width: side, height: side)
        }
    }

    private(set) var shape = Shape()
    private var months: [Month] = []
    private(set) var frames: [CGRect] = []
    private var height: CGFloat = 0
    /// Each place where a row of months begins, and the months in it.
    private var rows: [(top: CGFloat, bottom: CGFloat, months: Range<Int>)] = []

    static let month = "month"

    /// `room` is the height between the bars. Months that all fit there stand from the first place on. Otherwise, and as
    /// long as older ones may come, the last row is full and ends at the bottom, so that those above move nothing.
    func set(_ months: [Month], _ shape: Shape, isWhole: Bool, room: CGFloat) {
        (self.months, self.shape) = (months, shape)
        func lay(shift: Int, top: CGFloat) {
            (rows, frames) = ([], [])
            var y = top, next = 0
            while next < months.count {
                let end = min(months.count, next + shape.columns - (next == 0 ? shift : 0)), these = next..<end
                let tallest = these.map { shape.height(months[$0]) }.max() ?? 0
                for index in these {
                    let column = (index + shift) % shape.columns
                    frames.append(CGRect(x: shape.margin + CGFloat(column) * (shape.width + Shape.between.width), y: y, width: shape.width, height: shape.height(months[index])))
                }
                rows.append((y, y + tallest, these))
                y += tallest + Shape.between.height
                next = end
            }
            height = max(0, y - Shape.between.height)
        }
        lay(shift: 0, top: 0)
        if !isWhole || height > room {
            lay(shift: (shape.columns - months.count % shape.columns) % shape.columns, top: 0)
            if height < room, !months.isEmpty { lay(shift: (shape.columns - months.count % shape.columns) % shape.columns, top: room - height) }
        }
        invalidateLayout()
    }

    /// The months of the row nearest to a height.
    func row(at y: CGFloat) -> (top: CGFloat, bottom: CGFloat, months: Range<Int>)? { rows.first { $0.bottom + Shape.between.height > y } ?? rows.last }

    override var flipsHorizontallyInOppositeLayoutDirection: Bool { true }
    override var collectionViewContentSize: CGSize { CGSize(width: collectionView?.bounds.width ?? 0, height: height) }

    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        rows.filter { $0.top < rect.maxY && $0.bottom > rect.minY }.flatMap(\.months).flatMap { section in
            [layoutAttributesForSupplementaryView(ofKind: Self.month, at: IndexPath(item: 0, section: section))!]
                + months[section].days.indices.map { layoutAttributesForItem(at: IndexPath(item: $0, section: section))! }
                    .filter { $0.frame.minY < rect.maxY && $0.frame.maxY > rect.minY }
        }
    }

    override func layoutAttributesForItem(at index: IndexPath) -> UICollectionViewLayoutAttributes? {
        guard index.section < frames.count, index.item < months[index.section].days.count else { return nil }
        let attributes = UICollectionViewLayoutAttributes(forCellWith: index), month = months[index.section], origin = frames[index.section].origin
        attributes.frame = shape.frame(of: month.days[index.item].number, in: month).offsetBy(dx: origin.x, dy: origin.y)
        return attributes
    }

    override func layoutAttributesForSupplementaryView(ofKind kind: String, at index: IndexPath) -> UICollectionViewLayoutAttributes? {
        guard index.section < frames.count else { return nil }
        let attributes = UICollectionViewLayoutAttributes(forSupplementaryViewOfKind: kind, with: index)
        attributes.frame = frames[index.section]
        attributes.zIndex = -1
        return attributes
    }

    /// The controller lays the months out anew for another width.
    override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool { false }
}
