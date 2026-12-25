import Observation
import SwiftUI

/// One source on screen: what is shown, by day. Each photo stands alone, or alike ones are gathered into
/// stacks if he asked for that.
@MainActor @Observable
final class Scan {
    struct Day: Identifiable, Equatable {
        /// The first stack's name: flying west can make the same date come twice.
        var id: String { stacks[0].id }
        var number: Int
        var stacks: [Stack]
        var title: String { stacks[0].photos[0].when(.dateTime.weekday(.wide).day().month(.wide)) }
    }

    /// Where the choice to group is remembered, for every source.
    static let groupingKey = "group similar"

    private(set) var source: Source
    private(set) var ids: Set<String>
    /// The photos shown, in the order they are shown. Without grouping every stack holds one.
    private(set) var days: [Day] = []
    private(set) var counts = FilterCounts()
    private(set) var stackCount = 0
    private(set) var photoCount = 0
    /// How many photos have been read, while they are read for grouping.
    private(set) var progress: Int?
    var filter = GridFilter() {
        didSet { if filter != oldValue { settle() } }
    }
    var isGrouped: Bool {
        didSet { if isGrouped != oldValue { rebuild() } }
    }
    /// A finger on the grid, or the open viewer, holds back regrouping: tiles must not move under it.
    @ObservationIgnored var isTouched = false {
        didSet { if !isTouched, isWaiting { rebuild() } }
    }
    @ObservationIgnored private var isWaiting = false
    @ObservationIgnored private var sinceRebuild = 0
    @ObservationIgnored private var readings: [String: PhotoReading] = [:]
    @ObservationIgnored private var reads = 0
    /// The file types of photos in the library. Photos on a card bring theirs along.
    @ObservationIgnored private var kinds: [String: FileKind] = [:]
    @ObservationIgnored private var marks: [String: Decision]
    /// The marks as they were when the filter was chosen or the viewer was left.
    @ObservationIgnored private var settled: [String: Decision]
    /// Stacks made by hand.
    @ObservationIgnored var groups: [String: String] {
        didSet { if groups != oldValue, isGrouped { rebuild() } }
    }

    init(source: Source, decisions: Decisions, isGrouped: Bool = false) {
        self.source = source
        self.isGrouped = isGrouped
        ids = Set(source.photos.map(\.id))
        marks = decisions.marks
        settled = decisions.marks
        groups = decisions.groups
        rebuild()
    }

    /// The same source after something changed in Photos.
    func update(_ source: Source) {
        self.source = source
        ids = Set(source.photos.map(\.id))
        rebuild()
    }

    // MARK: Marks

    /// Takes in new marks. No photo leaves the grid by them, and one that passes the filter again comes back.
    func take(_ decisions: Decisions) {
        groups = decisions.groups
        guard marks != decisions.marks else { return }
        marks = decisions.marks
        let photos = choose()
        if photos.count != photoCount { gather(photos) }
    }

    /// Lets go of the photos that a mark has taken out of the filter.
    func settle() {
        settled = marks
        rebuild()
    }

    // MARK: Reading

    /// Looks inside what is new, then regroups once. Regrouping in small steps would keep moving the grid.
    /// Without grouping only a library is looked at, to find receipts and saved pictures. On a card there
    /// are none, and nothing is read.
    func read(with analyzer: Analyzer = .shared) async {
        reads += 1
        let mine = reads, isGrouped = isGrouped
        defer { if mine == reads { progress = nil } }
        guard isGrouped || source.card == nil else { return }
        let purpose = isGrouped ? Analyzer.Purpose.grouping : .kinds
        let known = await analyzer.known(source.photos)
        guard mine == reads, !Task.isCancelled else { return }
        if !known.isEmpty { readings = known; rebuild() }
        let open = await analyzer.open(source.photos, for: purpose)
        guard open > 0, mine == reads, !Task.isCancelled else { return }
        progress = isGrouped ? source.photos.count - open : nil
        await analyzer.read(source.photos, for: purpose) { [weak self] new in await self?.received(new) }
        // A later reading goes on in its place. And a card pulled out meanwhile leaves nothing to group.
        guard mine == reads, !Task.isCancelled else { return }
        regroup()
    }

    /// Asks Photos for the file types, for the filter alone.
    func readKinds() async {
        guard source.card == nil else { return }
        let new = await PhotoLibrary.fileKinds(of: source.photos.map(\.id))
        guard !Task.isCancelled, new != kinds else { return }
        kinds = new
        regroup()
    }

    private func received(_ new: [String: PhotoReading]) {
        readings.merge(new) { $1 }
        if let done = progress { progress = min(source.photos.count, done + new.count) }
        sinceRebuild += new.count
        // A very long source would otherwise stay ungrouped for minutes.
        if sinceRebuild >= 800 { sinceRebuild = 0; regroup() }
    }

    private func regroup() {
        if isTouched { isWaiting = true } else { rebuild() }
    }

    // MARK: What is shown

    private func choose() -> [Photo] {
        let new = Filtered(source.photos, filter, marks: marks, settled: settled, kinds: kinds, readings: readings)
        // From now on these stay too, whatever they are marked next.
        for id in new.arrived { settled[id] = marks[id] }
        if new.counts != counts { counts = new.counts }
        return new.shown
    }

    private func rebuild() {
        isWaiting = false
        let photos = choose()
        // Nothing is hidden any more, so there is no such choice.
        if filter.what == .hidden && photos.isEmpty && filter.mark == nil || filter.what == .everything && counts.hiddenCount == 0 { filter.what = .all; return }
        gather(photos)
    }

    private func gather(_ photos: [Photo]) {
        photoCount = photos.count
        let stacks: [Stack]
        if isGrouped {
            // A video is no shot of a scene, and stands alone unless he joins it to one.
            var groups = groups
            for video in photos where video.isVideo && groups[video.id] == nil { groups[video.id] = "video " + video.id }
            stacks = Stacker(similarity: PictureReader.similarity, framing: PictureReader.framing).stacks(photos, readings: readings, groups: groups)
        } else {
            stacks = photos.map { Stack(photos: [$0]) }
        }
        stackCount = stacks.count
        var days: [Day] = []
        for stack in stacks {
            let number = stack.photos[0].day
            if days.last?.number != number { days.append(Day(number: number, stacks: [stack])) } else { days[days.count - 1].stacks.append(stack) }
        }
        if days != self.days { self.days = days }
    }
}

extension Stack {
    /// The shot that stands for the stack in the grid: the first one kept, or the first one not yet out.
    func cover(_ decisions: Decisions) -> Photo {
        photos.first { decisions[$0.id] == .yes } ?? photos.first { decisions[$0.id] == nil } ?? photos[0]
    }

    /// Yes as soon as one shot is kept, No only when all are out.
    func decision(_ decisions: Decisions) -> Decision? {
        if photos.contains(where: { decisions[$0.id] == .yes }) { return .yes }
        return photos.allSatisfy { decisions[$0.id] == .no } ? .no : nil
    }
}
