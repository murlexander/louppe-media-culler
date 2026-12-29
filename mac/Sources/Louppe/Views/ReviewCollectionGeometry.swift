import AppKit
import SwiftUI

/// Identity and source index are presentation inputs. Neither selection nor
/// current belongs here: mounted cell content observes its existing state owner.
struct ReviewCollectionEntry: Hashable {
    let id: String
    let index: Int
    let physicalFileIDs: [String]
}

struct ReviewCollectionSection: Equatable {
    let id: AnyHashable
    let title: String?
    let entries: [ReviewCollectionEntry]
}

/// Built once per presentation generation, never for a current/selection change.
final class ReviewCollectionProjection {
    /// Whose live state the cells read. Between two projections of one owner,
    /// a tile whose entry is equal needs no rebinding. Nil: always rebind.
    let owner: ObjectIdentifier?
    let sections: [ReviewCollectionSection]
    let entries: [ReviewCollectionEntry]
    let sectionRanges: [Range<Int>]
    let sectionByPosition: [Int]

    init(sections: [ReviewCollectionSection], owner: ObjectIdentifier? = nil) {
        self.owner = owner
        self.sections = sections
        var entries: [ReviewCollectionEntry] = []
        var ranges: [Range<Int>] = []
        var sectionByPosition: [Int] = []
        for (sectionIndex, section) in sections.enumerated() {
            let start = entries.count
            for entry in section.entries {
                entries.append(entry)
                sectionByPosition.append(sectionIndex)
            }
            ranges.append(start..<entries.count)
        }
        self.entries = entries
        sectionRanges = ranges
        self.sectionByPosition = sectionByPosition
    }

    /// Takes one borrowed `items` value: each `@Published` read and each
    /// `individualFiles` copy costs more than the entry itself.
    convenience init(groups: [PreparedSessionIndex.VisibleGroup], items: [PhotoItem], owner: ObjectIdentifier) {
        self.init(sections: groups.map { group in
            ReviewCollectionSection(id: group.id, title: group.title, entries: group.entries.compactMap { entry in
                guard items.indices.contains(entry.index) else { return nil }
                let primary = items[entry.index].primaryFile.id
                return ReviewCollectionEntry(id: entry.id, index: entry.index, physicalFileIDs:
                    items[entry.index].pairedFile.map { [primary, $0.id] } ?? [primary])
            })
        }, owner: owner)
    }

    /// Linear on purpose: a follow or a restore looks up one ID, while a
    /// dictionary would hash every ID on each filter, sort and hidden mark.
    func position(ofID id: String) -> Int? { entries.lastIndex { $0.id == id } }
    func position(ofPhysicalFileID id: String) -> Int? { entries.lastIndex { $0.physicalFileIDs.contains(id) } }
}

/// SwiftUI may reevaluate an Equatable body after mounting with identical
/// inputs. Cache the actual immutable projection, rather than assuming a body
/// evaluation is a structural generation. Source equality borrows COW arrays.
@MainActor
final class ReviewCollectionProjectionCache<Source: Equatable> {
    private var source: Source?
    private var projection: ReviewCollectionProjection?

    func resolve(for source: Source, build: () -> ReviewCollectionProjection) -> ReviewCollectionProjection {
        if let projection, self.source == source { return projection }
        let result = build()
        self.source = source
        projection = result
        return result
    }
}

struct ReviewCollectionViewportReceipt: Equatable {
    let physicalFileID: String
    /// Signed distance from the viewport top to the actual media tile top.
    let topOffset: CGFloat
}

enum ReviewCollectionStyle: Equatable {
    case browser
    case grid(thumbnailSize: CGFloat)

    var spacing: CGFloat {
        self == .browser ? ReviewCollectionMetrics.browserSpacing : ReviewCollectionMetrics.gridSpacing
    }
    var topPadding: CGFloat {
        self == .browser ? ReviewCollectionMetrics.browserTopPadding : ReviewCollectionMetrics.gridTopPadding
    }
}

/// Only section geometry is retained. Item rectangles are constant-time integer
/// arithmetic; a viewport query binary-searches sections and visits visible rows.
struct ReviewCollectionGeometry {
    struct Section {
        let entryRange: Range<Int>
        let headerFrame: CGRect?
        let itemsTop: CGFloat
        let bottom: CGFloat
    }
    struct Element: Hashable {
        enum Key: Hashable { case item(Int), header(Int) }
        let key: Key
        let frame: CGRect

        static func == (lhs: Self, rhs: Self) -> Bool { lhs.key == rhs.key && lhs.frame == rhs.frame }
        func hash(into hasher: inout Hasher) { hasher.combine(key) }
    }

    let sections: [Section]
    let columns: Int
    let itemWidth: CGFloat
    let itemHeight: CGFloat
    let horizontalOrigin: CGFloat
    let contentHeight: CGFloat
    let width: CGFloat
    let spacing: CGFloat
    let rightToLeft: Bool

    init(projection: ReviewCollectionProjection, style: ReviewCollectionStyle,
         width: CGFloat, captionHeight: CGFloat, headerHeight: CGFloat,
         rightToLeft: Bool) {
        self.width = max(1, width)
        self.rightToLeft = rightToLeft
        spacing = style.spacing
        let available: CGFloat
        switch style {
        case .browser:
            available = ReviewCollectionMetrics.browserTileWidth
            columns = 1
            itemWidth = ReviewCollectionMetrics.browserTileWidth
            itemHeight = ReviewCollectionMetrics.browserTileHeight
            horizontalOrigin = ReviewCollectionMetrics.browserHorizontalInset
        case .grid(let thumbnailSize):
            available = ReviewCollectionMetrics.gridAvailableWidth(clipWidth: width)
            columns = ReviewCollectionMetrics.gridColumnCount(clipWidth: width, thumbnailSize: thumbnailSize)
            itemWidth = min(thumbnailSize * ReviewCollectionMetrics.gridMaximumTileGrowth,
                            max(1, (available - CGFloat(columns - 1) * spacing) / CGFloat(columns)))
            itemHeight = itemWidth + ReviewCollectionMetrics.captionSpacing + captionHeight
            horizontalOrigin = ReviewCollectionMetrics.gridLeadingOrigin(rightToLeft: rightToLeft)
                + max(0, (available - CGFloat(columns) * itemWidth - CGFloat(columns - 1) * spacing) / 2)
        }
        var result: [Section] = []
        var y = style.topPadding
        for (index, section) in projection.sections.enumerated() {
            let range = projection.sectionRanges[index]
            let header: CGRect?
            if section.title != nil, !range.isEmpty {
                header = CGRect(x: style == .browser ? ReviewCollectionMetrics.browserHorizontalInset
                                    : ReviewCollectionMetrics.gridLeadingOrigin(rightToLeft: rightToLeft), y: y,
                                width: available, height: headerHeight)
                y += headerHeight + spacing
            } else {
                header = nil
            }
            let top = y
            let rows = (range.count + columns - 1) / columns
            if rows > 0 { y += CGFloat(rows) * itemHeight + CGFloat(rows - 1) * spacing }
            result.append(Section(entryRange: range, headerFrame: header, itemsTop: top, bottom: y))
            if index + 1 < projection.sections.count, rows > 0 { y += spacing }
        }
        sections = result
        contentHeight = y + style.topPadding
    }

    func itemFrame(at position: Int, projection: ReviewCollectionProjection) -> CGRect? {
        guard projection.entries.indices.contains(position) else { return nil }
        let section = sections[projection.sectionByPosition[position]]
        let local = position - section.entryRange.lowerBound
        let column = local % columns
        let physicalColumn = rightToLeft ? columns - column - 1 : column
        return CGRect(x: horizontalOrigin + CGFloat(physicalColumn) * (itemWidth + spacing),
                      y: section.itemsTop + CGFloat(local / columns) * (itemHeight + spacing),
                      width: itemWidth, height: itemHeight)
    }

    /// The first item in reading order whose row intersects `visible`: the same
    /// item a viewport receipt names. O(log sections) without visiting rows.
    func firstVisiblePosition(in visible: CGRect) -> Int? {
        var low = 0
        var high = sections.count
        while low < high {
            let mid = (low + high) / 2
            if sections[mid].bottom <= visible.minY { low = mid + 1 } else { high = mid }
        }
        let stride = itemHeight + spacing
        for section in sections[low...] {
            if section.itemsTop >= visible.maxY { return nil }
            guard !section.entryRange.isEmpty else { continue }
            var row = max(0, Int(floor((visible.minY - section.itemsTop) / stride)))
            if section.itemsTop + CGFloat(row) * stride + itemHeight <= visible.minY { row += 1 }
            let position = section.entryRange.lowerBound + row * columns
            guard position < section.entryRange.upperBound else { continue }
            return section.itemsTop + CGFloat(row) * stride < visible.maxY ? position : nil
        }
        return nil
    }

    func elements(in rect: CGRect, projection: ReviewCollectionProjection) -> [Element] {
        guard !sections.isEmpty else { return [] }
        var low = 0
        var high = sections.count
        while low < high {
            let mid = (low + high) / 2
            if sections[mid].bottom < rect.minY { low = mid + 1 } else { high = mid }
        }
        var result: [Element] = []
        var sectionIndex = low
        while sectionIndex < sections.count {
            let section = sections[sectionIndex]
            if min(section.headerFrame?.minY ?? section.itemsTop, section.itemsTop) > rect.maxY { break }
            if let header = section.headerFrame, header.intersects(rect) {
                result.append(Element(key: .header(sectionIndex), frame: header))
            }
            let firstRow = max(0, Int(floor((rect.minY - section.itemsTop) / (itemHeight + spacing))))
            let lastRow = max(0, Int(floor((rect.maxY - section.itemsTop) / (itemHeight + spacing))))
            let start = min(section.entryRange.upperBound, section.entryRange.lowerBound + firstRow * columns)
            let end = min(section.entryRange.upperBound, section.entryRange.lowerBound + (lastRow + 1) * columns)
            if start < end {
                for position in start..<end {
                    if let frame = itemFrame(at: position, projection: projection), frame.intersects(rect) {
                        result.append(Element(key: .item(position), frame: frame))
                    }
                }
            }
            sectionIndex += 1
        }
        return result
    }
}

/// Share the exact caption/header shapes between native measurement and pixels.
struct ReviewGridCaption: View {
    let title: String
    var body: some View {
        Text(title).font(.caption).foregroundStyle(.secondary)
            .lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity)
    }
}

struct ReviewGroupHeader: View {
    let title: String
    let style: ReviewCollectionStyle
    var body: some View {
        HStack(spacing: style == .browser ? 6 : 8) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                .help(title).layoutPriority(1)
                .accessibilityAddTraits(.isHeader)
            // Keep the rule horizontal and let the single-line title set the height.
            VStack {
                Divider()
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, style == .browser ? 0 : 4)
        .padding(.vertical, style == .browser ? 3 : 4)
    }
}

/// Vertical placement of a fitted photo in its slot (top-left origin).
/// Grid rests photos on their filename caption; the filmstrip centers them.
enum TileMediaAlignment: Sendable {
    case center
    case bottom
}

/// The photo and every tile adornment share this aspect-fit rectangle.
/// Unknown or nonvisual media fills the whole slot.
enum TileMediaGeometry {
    static func fittedRect(in slot: CGRect, imageSize: CGSize?,
                           alignment: TileMediaAlignment = .center) -> CGRect {
        guard let imageSize, imageSize.width.isFinite, imageSize.height.isFinite,
              imageSize.width > 0, imageSize.height > 0 else { return slot }
        let scale = min(slot.width / imageSize.width, slot.height / imageSize.height)
        let size = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
        let y = alignment == .bottom ? slot.maxY - size.height : slot.midY - size.height / 2
        return CGRect(x: slot.midX - size.width / 2, y: y,
                      width: size.width, height: size.height)
    }

    static func imageSize(for item: PhotoItem, loadedImage: NSImage?) -> CGSize? {
        guard item.hasVisualPreview else { return nil }
        return item.videoDimensions ?? loadedImage?.size
    }
}

/// Accepts the unchanged slot proposal, placing its single decorated photo
/// inside it without per-cell geometry readers or layout preferences.
struct TilePhotoLayout: Layout {
    let imageSize: CGSize?
    var alignment: TileMediaAlignment = .center

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions(by: CGSize(width: ReviewCollectionMetrics.browserTileWidth,
                                                            height: ReviewCollectionMetrics.browserTileHeight))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rect = TileMediaGeometry.fittedRect(in: bounds, imageSize: imageSize, alignment: alignment)
        for subview in subviews {
            subview.place(at: CGPoint(x: rect.midX, y: rect.midY), anchor: .center,
                          proposal: ProposedViewSize(rect.size))
        }
    }
}

/// Only mounted Grid cells report their displayed size. Retained thumbnail
/// pixels may outlive NSCache entries, so drag ownership must use these sizes.
@MainActor
final class GridTileImageSizes {
    private var reports: [PhotoContentRevision: (tile: ObjectIdentifier, size: CGSize)] = [:]

    /// Not `reports[revision]?.size`: Swift 6.4 debug builds return garbage for
    /// a missing key there.
    subscript(revision: PhotoContentRevision) -> CGSize? { reports[revision].map { $0.size } }

    /// Tiles can trade photos in one pass. The one letting a photo go must not
    /// drop the size its new tile already reported.
    func report(_ size: CGSize?, for revision: PhotoContentRevision, from tile: ObjectIdentifier) {
        if let size {
            reports[revision] = (tile, size)
        } else if reports[revision]?.tile == tile {
            reports[revision] = nil
        }
    }
}
