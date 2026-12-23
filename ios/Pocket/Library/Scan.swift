import Observation
import SwiftUI

/// One source on screen: what is shown, gathered into stacks, by day.
@MainActor @Observable
final class Scan {
    struct Day: Identifiable, Equatable {
        let id: Date
        var stacks: [Stack]
    }

    let source: Source
    private(set) var days: [Day] = []
    private(set) var filtered = Filtered(shown: [], hidden: [:])
    private(set) var stackCount = 0
    /// How many photos have been read, while reading.
    private(set) var progress: Int?
    var show: Show = .cameraOnly {
        didSet { if show != oldValue { rebuild() } }
    }
    /// A finger on the grid holds back regrouping: tiles must not move under it.
    @ObservationIgnored var isTouched = false {
        didSet { if !isTouched, isWaiting { rebuild() } }
    }
    @ObservationIgnored private var isWaiting = false
    @ObservationIgnored private var sinceRebuild = 0
    @ObservationIgnored private var readings: [String: PhotoReading] = [:]
    /// Never hidden, whatever kind of picture they are.
    @ObservationIgnored var picks: Set<String>

    init(source: Source, picks: Set<String>) {
        self.source = source
        self.picks = picks
        rebuild()
    }

    /// Reads what is new, then regroups once. Regrouping in small steps would keep moving the grid.
    func read(with analyzer: Analyzer = .shared) async {
        let known = await analyzer.known(source.photos)
        if !known.isEmpty { readings = known; rebuild() }
        guard known.count < source.photos.count else { return }
        progress = known.count
        await analyzer.read(source.photos) { [weak self] new in await self?.received(new) }
        guard !Task.isCancelled else { return }
        progress = nil
        regroup()
    }

    private func received(_ new: [String: PhotoReading]) {
        readings.merge(new) { $1 }
        progress = readings.count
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
        let stacks = Stacker(similarity: PictureReader.similarity).stacks(filtered.shown, readings: readings)
        stackCount = stacks.count
        let calendar = Calendar.current
        var days: [Day] = []
        for stack in stacks {
            let day = calendar.startOfDay(for: stack.date)
            if days.last?.id != day { days.append(Day(id: day, stacks: [])) }
            days[days.count - 1].stacks.append(stack)
        }
        self.days = days
    }
}

extension Stack {
    /// The shot that stands for the stack in the grid: the first one kept, or the first one taken.
    func cover(_ decisions: Decisions) -> Photo { photos.first { decisions[$0.id] == .yes } ?? photos[0] }

    /// Yes as soon as one shot is kept, No only when all are out.
    func decision(_ decisions: Decisions) -> Decision? {
        if photos.contains(where: { decisions[$0.id] == .yes }) { return .yes }
        return photos.allSatisfy { decisions[$0.id] == .no } ? .no : nil
    }
}
