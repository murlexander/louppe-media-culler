import Foundation

/// The located items of the visible set, in display order. Items keep their
/// index in `SessionStore.items`; a new item list makes a new value.
struct MapPointSet: Sendable {
    let points: [WorldPoint]
    let itemIndices: [Int]
    /// Visible items that have no location.
    let withoutLocation: Int
    /// The smallest rectangle around every point.
    let bounds: WorldRect?
    private let pointByItem: [Int: Int32]

    init(items: [PhotoItem], visibleIndices: [Int]) {
        var points: [WorldPoint] = []
        var itemIndices: [Int] = []
        points.reserveCapacity(visibleIndices.count)
        itemIndices.reserveCapacity(visibleIndices.count)
        for index in visibleIndices where items.indices.contains(index) {
            guard let location = items[index].location else { continue }
            points.append(WorldPoint(location))
            itemIndices.append(index)
        }
        self.init(points: points, itemIndices: itemIndices,
                  withoutLocation: visibleIndices.count - points.count)
    }

    init(points: [WorldPoint], itemIndices: [Int], withoutLocation: Int = 0) {
        self.points = points
        self.itemIndices = itemIndices
        self.withoutLocation = withoutLocation
        bounds = WorldRect.fitting(points)
        var pointByItem: [Int: Int32] = [:]
        pointByItem.reserveCapacity(itemIndices.count)
        for (point, item) in itemIndices.enumerated() { pointByItem[item] = Int32(point) }
        self.pointByItem = pointByItem
    }

    func point(forItem index: Int) -> Int? { pointByItem[index].map(Int.init) }
}

/// Every pin of the whole world for one zoom step. Panning only picks from it;
/// nothing is grouped again until the zoom step or the visible items change.
struct MapClusterLevel: Sendable {
    struct Cluster: Sendable, Equatable {
        /// The members' average position; one photo's own position.
        let center: WorldPoint
        /// Into `members`.
        let range: Range<Int>
        var count: Int { range.count }
    }

    let step: Int
    let clusters: [Cluster]
    /// Positions in the point set, grouped by cluster, in display order.
    let members: [Int32]
    /// The cluster of each point.
    let clusterByPoint: [Int32]

    func members(of cluster: Int) -> ArraySlice<Int32> { members[clusters[cluster].range] }

    /// Two steps double the scale. Rounding down keeps pins at least the
    /// wanted distance apart between steps.
    static func step(pointsPerWorld: Double) -> Int {
        guard pointsPerWorld.isFinite, pointsPerWorld > basePoints else { return 0 }
        return min(Int((log2(pointsPerWorld / basePoints) * 2).rounded(.down)), maximumStep)
    }

    static func pointsPerWorld(step: Int) -> Double { basePoints * pow(2, Double(step) / 2) }

    private static let basePoints = 128.0
    /// Finer than MapKit's closest zoom.
    static let maximumStep = 46

    /// Groups points whose pins would touch. `spacing` is the pin size plus its
    /// gap in points. The first pass drops points into a fixed world grid, so
    /// the result never depends on the viewport; later passes join neighbours
    /// until no two pins overlap. Returns nil when cancelled.
    static func make(_ set: MapPointSet, step: Int, spacing: Double,
                     isCancelled: () -> Bool = { false }) -> MapClusterLevel? {
        let points = set.points
        let distance = spacing / pointsPerWorld(step: step)
        let columns = max(Int((1 / distance).rounded(.up)), 1)
        func cell(_ x: Double, _ y: Double) -> (Int, Int) {
            (min(Int(x / distance), columns - 1), min(Int(y / distance), columns - 1))
        }
        func key(_ column: Int, _ row: Int) -> UInt64 { UInt64(row) &* UInt64(columns) &+ UInt64(column) }

        struct Group { var x: Double; var y: Double; var count: Int; var first: Int }
        var groups: [Group] = []
        var groupByKey: [UInt64: Int32] = [:]
        var groupByPoint = [Int32](repeating: 0, count: points.count)
        for (index, point) in points.enumerated() {
            if index % 8_192 == 0, isCancelled() { return nil }
            let (column, row) = cell(point.x, point.y)
            let cellKey = key(column, row)
            if let group = groupByKey[cellKey] {
                groups[Int(group)].x += point.x
                groups[Int(group)].y += point.y
                groups[Int(group)].count += 1
                groupByPoint[index] = group
            } else {
                groupByKey[cellKey] = Int32(groups.count)
                groupByPoint[index] = Int32(groups.count)
                groups.append(Group(x: point.x, y: point.y, count: 1, first: index))
            }
        }

        // x and y hold sums; a group's center is its sum over its count.
        var parent = Array(groups.indices)
        var active = Array(groups.indices)
        while true {
            if isCancelled() { return nil }
            // The largest group keeps its place and absorbs its neighbours.
            active.sort {
                groups[$0].count != groups[$1].count ? groups[$0].count > groups[$1].count
                    : groups[$0].first < groups[$1].first
            }
            var byCell: [UInt64: [Int]] = [:]
            byCell.reserveCapacity(active.count)
            for group in active {
                let count = Double(groups[group].count)
                let (column, row) = cell(groups[group].x / count, groups[group].y / count)
                byCell[key(column, row), default: []].append(group)
            }
            var merged = false
            for group in active where parent[group] == group {
                let x = groups[group].x / Double(groups[group].count)
                let y = groups[group].y / Double(groups[group].count)
                let (column, row) = cell(x, y)
                for nearRow in max(row - 1, 0)...min(row + 1, columns - 1) {
                    for nearColumn in max(column - 1, 0)...min(column + 1, columns - 1) {
                        for other in byCell[key(nearColumn, nearRow)] ?? []
                        where other != group && parent[other] == other {
                            let count = Double(groups[other].count)
                            guard abs(groups[other].x / count - x) < distance,
                                  abs(groups[other].y / count - y) < distance else { continue }
                            parent[other] = group
                            groups[group].x += groups[other].x
                            groups[group].y += groups[other].y
                            groups[group].count += groups[other].count
                            groups[group].first = min(groups[group].first, groups[other].first)
                            merged = true
                        }
                    }
                }
            }
            guard merged else { break }
            active.removeAll { parent[$0] != $0 }
        }
        func root(_ group: Int) -> Int {
            var group = group
            while parent[group] != group { group = parent[group] }
            return group
        }

        // Pins come out in the display order of their first photo.
        active.sort { groups[$0].first < groups[$1].first }
        var clusterByGroup = [Int32](repeating: 0, count: groups.count)
        for (cluster, group) in active.enumerated() { clusterByGroup[group] = Int32(cluster) }
        for group in groups.indices where parent[group] != group { clusterByGroup[group] = clusterByGroup[root(group)] }
        var clusters: [Cluster] = []
        clusters.reserveCapacity(active.count)
        var start = 0
        for group in active {
            let value = groups[group]
            let center = value.count == 1 ? points[value.first]
                : WorldPoint(x: value.x / Double(value.count), y: value.y / Double(value.count))
            clusters.append(Cluster(center: center, range: start..<(start + value.count)))
            start += value.count
        }
        var next = clusters.map(\.range.lowerBound)
        var members = [Int32](repeating: 0, count: points.count)
        for index in points.indices {
            let cluster = clusterByGroup[Int(groupByPoint[index])]
            groupByPoint[index] = cluster
            members[next[Int(cluster)]] = Int32(index)
            next[Int(cluster)] += 1
        }
        return MapClusterLevel(step: step, clusters: clusters, members: members, clusterByPoint: groupByPoint)
    }
}
