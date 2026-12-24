import Observation
import SwiftUI

/// One source on screen: what is shown, gathered into stacks, by day.
@MainActor @Observable
final class Scan {
    struct Day: Identifiable, Equatable {
        /// The first stack's name: flying west can make the same date come twice.
        var id: String { stacks[0].id }
        var number: Int
        var stacks: [Stack]
        var title: String { stacks[0].photos[0].when(.dateTime.weekday(.wide).day().month(.wide)) }
    }

    private(set) var source: Source
    private(set) var ids: Set<String>
    private(set) var days: [Day] = []
    private(set) var filtered = Filtered(shown: [], hidden: [:])
    private(set) var stackCount = 0
    /// How many photos have been read, while reading.
    private(set) var progress: Int?
    var show: Show = .cameraOnly {
        didSet { if show != oldValue { rebuild() } }
    }
    /// A finger on the grid, or the open viewer, holds back regrouping: tiles must not move under it.
    @ObservationIgnored var isTouched = false {
        didSet { if !isTouched, isWaiting { rebuild() } }
    }
    @ObservationIgnored private var isWaiting = false
    @ObservationIgnored private var sinceRebuild = 0
    @ObservationIgnored private var readings: [String: PhotoReading] = [:]
    /// Never hidden, whatever kind of picture they are.
    @ObservationIgnored var picks: Set<String>
    /// Stacks made by hand.
    @ObservationIgnored var groups: [String: String] {
        didSet { if groups != oldValue { rebuild() } }
    }

    init(source: Source, decisions: Decisions) {
        self.source = source
        ids = Set(source.photos.map(\.id))
        picks = Set(decisions.order)
        groups = decisions.groups
        rebuild()
    }

    /// The same source after something changed in Photos.
    func update(_ source: Source) {
        self.source = source
        ids = Set(source.photos.map(\.id))
        rebuild()
    }

    /// Reads what is new, then regroups once. Regrouping in small steps would keep moving the grid.
    func read(with analyzer: Analyzer = .shared) async {
        let known = await analyzer.known(source.photos)
        if !known.isEmpty { readings = known; rebuild() }
        let open = await analyzer.open(source.photos)
        guard open > 0, !Task.isCancelled else { return }
        progress = source.photos.count - open
        await analyzer.read(source.photos) { [weak self] new in await self?.received(new) }
        // Also when the card was pulled out meanwhile: nothing is being grouped any more.
        progress = nil
        guard !Task.isCancelled else { return }
        regroup()
    }

    private func received(_ new: [String: PhotoReading]) {
        readings.merge(new) { $1 }
        progress = min(source.photos.count, (progress ?? 0) + new.count)
        sinceRebuild += new.count
        // A very long source would otherwise stay ungrouped for minutes.
        if sinceRebuild >= 800 { sinceRebuild = 0; regroup() }
    }

    private func regroup() {
        if isTouched { isWaiting = true } else { rebuild() }
    }

    private func rebuild() {
        isWaiting = false
        filtered = CameraFilter.apply(show, to: source.photos, readings: readings, keeping: picks)
        if show == .hidden, filtered.shown.isEmpty { show = .cameraOnly; return }
        // A video is no shot of a scene, and stands alone unless he joins it to one.
        var groups = groups
        for video in filtered.shown where video.isVideo && groups[video.id] == nil { groups[video.id] = "video " + video.id }
        let stacks = Stacker(similarity: PictureReader.similarity, framing: PictureReader.framing).stacks(filtered.shown, readings: readings, groups: groups)
        stackCount = stacks.count
        var days: [Day] = []
        for stack in stacks {
            let number = stack.photos[0].day
            if days.last?.number != number { days.append(Day(number: number, stacks: [stack])) } else { days[days.count - 1].stacks.append(stack) }
        }
        self.days = days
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
