import Observation
import Photos
import SwiftUI

/// One source on screen: what is shown, in order. Each photo stands alone, or alike ones are gathered into
/// stacks if he asked for that.
@MainActor @Observable
final class Scan {
    /// Where the choice to group is remembered, for every source.
    static let groupingKey = "group similar"

    private(set) var source: Source { didSet { places = nil } }
    /// Where each photo stands, made when it is first asked for.
    @ObservationIgnored private var places: [String: Int]?
    private(set) var ids: Set<String>
    /// The photos shown, in the order they are shown. Without grouping every stack holds one.
    private(set) var stacks: [Stack] = []
    private(set) var counts = FilterCounts()
    private(set) var photoCount = 0
    /// How many photos have been read, while they are read for grouping.
    private(set) var progress: Int?
    /// Every picture here has been looked at, so the grid shows no receipt by mistake.
    private(set) var isRead = false
    var filter = GridFilter() {
        didSet { if filter != oldValue { settle() } }
    }
    var isGrouped: Bool {
        didSet {
            guard isGrouped != oldValue else { return }
            stopReading()
            rebuild()
        }
    }
    /// A finger on the grid, or the open viewer, holds back regrouping: tiles must not move under it.
    @ObservationIgnored var isTouched = false {
        didSet {
            catchUp()
            if !isTouched, let action = atRest { atRest = nil; action() }
        }
    }
    @ObservationIgnored private var atRest: (() -> Void)?

    /// Does this now, or as soon as no finger is on the grid, it has stopped, and the viewer is closed.
    /// The last one asked for counts.
    func whenAtRest(_ action: @escaping () -> Void) { if isTouched { atRest = action } else { atRest = nil; action() } }

    /// For a moment after a mark too, or the next tap could land on a tile that has just moved there.
    @ObservationIgnored private var isMarking = false {
        didSet { catchUp() }
    }
    @ObservationIgnored private var marking: Task<Void, Never>?
    private var isHeld: Bool { isTouched || isMarking }
    @ObservationIgnored private var isWaiting = false
    @ObservationIgnored private var sinceRebuild = 0
    /// What the grid goes by, and what has been read since. The new ones hide pictures and change stacks,
    /// so they wait until nothing holds the grid.
    @ObservationIgnored private var readings: [String: PhotoReading] = [:]
    @ObservationIgnored private var fresh: [String: PhotoReading] = [:]
    /// There is one reading at a time, and none once the screen is left.
    @ObservationIgnored private var reading: Task<Void, Never>?
    @ObservationIgnored private var reads = 0
    @ObservationIgnored private var kindReads = 0
    @ObservationIgnored private var isLeft = false
    /// The file types of photos in the library. Photos on a card bring theirs along.
    @ObservationIgnored private var kinds: [String: FileKind] = [:]
    @ObservationIgnored private var decisions: Decisions
    /// The marks of the photos here, by the names they have here.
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
        let ids = Set(source.photos.map(\.id)), marks = Self.marks(of: ids, in: source, decisions)
        (self.ids, self.decisions, self.marks, settled) = (ids, decisions, marks, marks)
        groups = decisions.groups
        rebuild()
    }

    /// The same source after something changed in Photos or on the card, or with the files of each shot
    /// together or apart from now on.
    func update(_ source: Source) {
        let isOther = source.isSeparate != self.source.isSeparate, old = ids
        self.source = source
        noteRead()
        ids = Set(source.photos.map(\.id))
        marks = Self.marks(of: ids, in: source, decisions)
        guard isOther else {
            for id in ids where !old.contains(id) { settled[id] = marks[id] }
            return rebuild()
        }
        // A type he chose may have no photos now, as RAW + JPEG has none once they are apart.
        for kind in filter.chosen where !source.photos.contains(where: { $0.files == kind }) { filter.toggle(kind) }
        settle()
    }

    /// These of its photos as they stand in the grid.
    func inOrder(_ ids: [String]) -> [String] {
        guard ids.count > 1 else { return ids }
        let places = places ?? Dictionary(source.photos.enumerated().map { ($1.id, $0) }) { first, _ in first }
        self.places = places
        return ids.sorted { places[$0, default: .max] < places[$1, default: .max] }
    }

    private static func marks(of ids: Set<String>, in source: Source, _ decisions: Decisions) -> [String: Decision] {
        source.card == nil ? decisions.marks : decisions.marks(of: ids)
    }

    /// What is read and compared for grouping: whole shots, whether or not their files are shown apart.
    var scenes: [Photo] { source.isSeparate ? Self.shots(source.photos) : source.photos }

    private static func shots(_ photos: [Photo]) -> [Photo] {
        var seen = Set<String>()
        return photos.lazy.map(\.shot).filter { seen.insert($0.id).inserted }
    }

    // MARK: Deleting

    /// Whether each photo can be deleted and what goes with it, once Photos has said so.
    private(set) var canDelete: [String: Deletable] = [:]
    /// From his tap until Photos has answered.
    var isDeleting = false

    func readCanDelete(from library: any PhotoRemover = LibraryRemover()) async {
        guard source.card == nil else { return }
        learn(await library.canDelete(source.photos.map(\.id)))
    }

    func learn(_ new: [String: Deletable]) { canDelete.merge(new) { $1 } }

    /// What can be deleted now: only photos in the grid that pass the filter with their marks of this moment.
    /// Nothing on a card. A picture not read yet may be a receipt that the grid is about to hide, so the
    /// unmarked ones wait until all have been read. They are offered only once a photo here is marked Yes: before
    /// that, no choice was made and it would delete them all.
    func removals(_ decisions: Decisions) -> [Removal] {
        guard source.card == nil else { return [] }
        let marks = decisions.marks, known = fresh.isEmpty ? readings : readings.merging(fresh) { $1 }
        let here = passing(stacks.flatMap(\.photos), marks, known)
        let isWaiting = !isRead && filter.what != .everything && here.contains { marks[$0.id] == nil && !$0.isScreenshot && known[$0.id] == nil }
        let hasYes = source.photos.contains { marks[$0.id] == .yes }
        return Removal.choices(among: here, marks: marks, canDelete: canDelete, isWaiting: isWaiting).filter { hasYes || $0.what != .noAndUnmarked }
    }

    /// Those marked Yes among the chosen types, in the order of the grid. Share and an album take these.
    func picks(_ decisions: Decisions) -> [String] {
        let marks = Self.marks(of: ids, in: source, decisions)
        return passing(source.photos.filter { marks[$0.id] == .yes }, marks, fresh.isEmpty ? readings : readings.merging(fresh) { $1 }, GridFilter(what: filter.what)).map(\.id)
    }

    private func passing(_ photos: [Photo], _ marks: [String: Decision], _ known: [String: PhotoReading], _ other: GridFilter? = nil) -> [Photo] {
        Filtered(photos, other ?? filter, marks: marks, settled: marks, kinds: kinds, readings: known).shown
    }

    /// How many photos Delete No would take now. The bar asks at every mark, so only those marked No are looked at.
    func countOfNo(_ decisions: Decisions) -> Int {
        guard source.card == nil else { return 0 }
        let marks = decisions.marks, no = stacks.flatMap { $0.photos.filter { marks[$0.id] == .no } }
        guard !no.isEmpty else { return 0 }
        let here = passing(no, marks, fresh.isEmpty ? readings : readings.merging(fresh) { $1 })
        return Removal.choices(among: here, marks: marks, canDelete: canDelete).first { $0.what == .no }?.ids.count ?? 0
    }

    /// These are gone from the library. The app hears of it from Photos too, but only a moment later.
    func remove(_ gone: Set<String>) {
        // The cover of a burst can go once no other shot of it is left.
        for id in canDelete.keys { canDelete[id]!.brings.subtract(gone) }
        update(Source(id: source.id, kind: source.kind, title: source.title, dates: source.dates, photos: source.photos.filter { !gone.contains($0.id) }))
    }

    /// Photos he threw out in the viewer with a long press, the latest last. They are gone from the screen, and
    /// deleted once iOS has asked about all of them, when he leaves the viewer. Each is marked No, so what stays
    /// in Photos after all is still a No. `at` lets Undo take back the later one first, a photo thrown out or a mark.
    private(set) var dropped: [(id: String, isMarked: Bool, at: ContinuousClock.Instant)] = []

    func drop(_ id: String, _ model: LouppeModel) {
        let isNew = model.decisions[id] != .no
        model.change { $0.mark([id], .no) }
        dropped.append((id, isNew, .now))
        rebuild()
    }

    /// Brings back the last one as it was marked before, unless he has marked something since.
    func takeBackDrop(_ model: LouppeModel) -> String? {
        guard let last = dropped.last, !model.decisions.hasStep(after: last.at, in: ids) else { return nil }
        dropped.removeLast()
        if last.isMarked { _ = model.undo(in: [last.id]) }
        take(model.decisions)
        rebuild()
        return last.id
    }

    /// He left the viewer and iOS has asked. Whatever is not deleted is shown again.
    func endDrops() {
        guard !dropped.isEmpty else { return }
        dropped = []
        rebuild(isHeld: false)
    }

    // MARK: Marks

    /// Takes in new marks. No photo leaves the grid by them, and one that passes the filter again comes back.
    func take(_ decisions: Decisions) {
        groups = decisions.groups
        self.decisions = decisions
        let new = Self.marks(of: ids, in: source, decisions)
        guard marks != new else { return }
        marks = new
        marking?.cancel()
        isMarking = true
        marking = Task { [weak self] in
            try? await Task.sleep(for: Self.markingPause)
            if !Task.isCancelled { self?.isMarking = false }
        }
        let photos = choose(keeping: shown)
        if photos.count != photoCount { gather(photos) }
    }

    /// Longer than the pause between two quick taps.
    static let markingPause = Duration.seconds(1.2)

    /// Lets go of the photos that a mark has taken out of the filter.
    func settle() {
        settled = marks
        rebuild(isHeld: false)
    }

    // MARK: Reading

    /// Looks inside what is new, then regroups once. Regrouping in small steps would keep moving the grid.
    /// Without grouping only a library is looked at, to find receipts and saved pictures. On a card there
    /// are none, and nothing is read.
    func read(with analyzer: Analyzer = .shared) async {
        guard !Task.isCancelled, !isLeft else { return }
        stopReading()
        let mine = reads
        let task = Task { await look(with: analyzer, as: mine) }
        reading = task
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    private func look(with analyzer: Analyzer, as mine: Int) async {
        defer { if mine == reads { progress = nil } }
        guard isGrouped || source.card == nil else { return }
        let purpose = isGrouped ? Analyzer.Purpose.grouping : .kinds
        let photos = scenes, known = await analyzer.known(photos)
        guard mine == reads, !Task.isCancelled else { return }
        if !known.isEmpty { fresh.merge(known) { $1 }; regroup() }
        noteRead()
        let open = await analyzer.open(photos, for: purpose)
        guard open > 0, mine == reads, !Task.isCancelled else { return }
        progress = isGrouped ? photos.count - open : nil
        await analyzer.read(photos, for: purpose) { [weak self] new in await self?.received(new, by: mine) }
        // A card pulled out meanwhile leaves nothing to group.
        guard mine == reads, !Task.isCancelled else { return }
        regroup()
    }

    private func stopReading() {
        reads += 1
        reading?.cancel()
        reading = nil
        progress = nil
    }

    /// The screen is left: nothing is read for it any more.
    func leave() {
        isLeft = true
        kindReads += 1
        stopReading()
    }

    func enter() { isLeft = false }

    /// Asks Photos for the file types, for the filter alone. Two may be under way after a change in
    /// Photos, and the later one counts whichever ends first.
    func readKinds(of assets: () async -> [String: PHAsset]) async {
        guard source.card == nil, !Task.isCancelled, !isLeft else { return }
        kindReads += 1
        let mine = kindReads, new = await PhotoLibrary.fileKinds(of: assets())
        guard mine == kindReads, !Task.isCancelled, new != kinds else { return }
        kinds = new
        regroup()
    }

    private func received(_ new: [String: PhotoReading], by reader: Int) {
        // What was read is true, whoever asked for it.
        fresh.merge(new) { $1 }
        noteRead()
        guard reader == reads else { if !isLeft { regroup() }; return }
        if let done = progress { progress = min(scenes.count, done + new.count) }
        sinceRebuild += new.count
        // A very long source would otherwise stay ungrouped for minutes.
        if sinceRebuild >= 800 { sinceRebuild = 0; regroup() }
    }

    private func noteRead() {
        let new = source.photos.allSatisfy { readings[$0.id] != nil || fresh[$0.id] != nil }
        if new != isRead { isRead = new }
    }

    private func regroup() {
        if isHeld { isWaiting = true } else { rebuild() }
    }

    private func catchUp() { if isWaiting, !isHeld { rebuild() } }

    // MARK: What is shown

    @ObservationIgnored private var shown: Set<String> = []

    private func choose(keeping kept: Set<String> = []) -> [Photo] {
        let out = Set(dropped.map(\.id)), photos = out.isEmpty ? source.photos : source.photos.filter { !out.contains($0.id) }
        let new = Filtered(photos, filter, marks: marks, settled: settled, keeping: kept, kinds: kinds, readings: readings)
        // From now on these stay too, whatever they are marked next.
        for id in new.arrived { settled[id] = marks[id] }
        if new.counts != counts { counts = new.counts }
        return new.shown
    }

    /// While something holds the grid, no photo leaves it but one that is gone from the source.
    private func rebuild(isHeld: Bool? = nil) {
        let isHeld = isHeld ?? self.isHeld
        isWaiting = isHeld
        if !isHeld { readings.merge(fresh) { $1 }; fresh = [:] }
        let photos = choose(keeping: isHeld ? shown : [])
        // Nothing is hidden any more, so there is no such choice. One thrown out in the viewer may still come back.
        if filter.what == .everything && counts.hiddenCount == 0 && dropped.isEmpty { filter.what = .all; return }
        gather(photos)
    }

    private func gather(_ photos: [Photo]) {
        photoCount = photos.count
        shown = Set(photos.lazy.map(\.id))
        let stacks: [Stack]
        if isGrouped {
            let files = source.isSeparate ? Dictionary(grouping: photos) { CardPhoto.shot(of: $0.id) } : [:]
            // A video is no shot of a scene, and stands alone unless it was joined to one by hand.
            var groups = groups
            let shots = source.isSeparate ? Self.shots(photos) : photos
            for video in photos where video.isVideo && groups[video.id] == nil { groups[video.id] = "video " + video.id }
            stacks = Stacker(similarity: PictureReader.similarity, framing: PictureReader.framing).stacks(shots, readings: readings, groups: groups).map { stack in
                // Both files of a shot lie in the stack of the shot.
                source.isSeparate ? Stack(photos: stack.photos.flatMap { files[$0.id]! }) : stack
            }
        } else {
            stacks = photos.map { Stack(photos: [$0]) }
        }
        if stacks != self.stacks { self.stacks = stacks }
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
