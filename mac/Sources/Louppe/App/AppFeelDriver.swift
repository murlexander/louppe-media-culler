#if LOUPPE_TEST_SEAMS
import AppKit

/// Times input in the whole running app: its scene, menus and `NSApp.run`,
/// which the hosted window of the feel test leaves out. Started by
/// `Tests/run_feel_tests.sh app`; Docs/SPEED_TESTS.md explains the rows.
@MainActor
final class AppFeelDriver {
    /// The format Tests/compare_feel.py reads.
    private struct Row: Codable {
        let path: String, name: String, unit: String
        let value: Double
        var samples: [Double]
    }
    private struct Document: Codable {
        let schemaVersion: Int
        let folder: String
        let files: Int
        let startedAt: Date
        let seconds: Double
        let context: [String: String]
        let rows: [Row]
    }
    /// The main thread between waking and sleeping again, after Core Animation's commit.
    private struct Busy { let start: Double, end: Double, instructions: Double }

    private let store: SessionStore, window: NSWindow, startedAt = Date()
    private var wokeAt: Double?
    private var busy: [Busy] = []
    private var observers: [CFRunLoopObserver] = []
    private var afterBusy: ((Double) -> Void)?
    /// Checked on every turn of the loop, also between two jobs without sleep.
    private var onTurn: (() -> Void)?
    private var order: [(path: String, name: String, unit: String)] = []
    private var samples: [String: [Double]] = [:]
    /// The first take of each kind loads code and fills caches.
    private var isWarmUp = false

    init(store: SessionStore) throws {
        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain }) else {
            throw AppSceneDriver.Failure(description: "No session window")
        }
        self.store = store
        self.window = window
        func observe(_ activity: CFRunLoopActivity, order: Int, _ body: @escaping @MainActor () -> Void) {
            let observer = CFRunLoopObserverCreateWithHandler(nil, activity.rawValue, true, order) { _, _ in
                MainActor.assumeIsolated { body() }
            }!
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
            observers.append(observer)
        }
        observe([.beforeTimers, .beforeSources], order: .min) { [unowned self] in onTurn?() }
        // Not the loop's entry and exit: AppKit dispatches an event between two runs of the loop.
        observe(.afterWaiting, order: .min) { [unowned self] in if wokeAt == nil { wokeAt = Self.now } }
        observe(.beforeWaiting, order: .max) { [unowned self] in
            guard let start = wokeAt else { return }
            wokeAt = nil
            let end = Self.now
            busy.append(Busy(start: start, end: end, instructions: Self.instructions))
            afterBusy?(end)
        }
    }

    func run() async throws -> Data {
        window.setContentSize(NSSize(width: 1100, height: 700))
        SessionKeyMonitorTestProbe.overrideKeyWindow(with: window)
        defer {
            SessionKeyMonitorTestProbe.overrideKeyWindow(with: nil)
            observers.forEach(CFRunLoopObserverInvalidate)
        }
        try await use(.gallery)
        let runs = runs(), isLarge = store.items.count >= 5_000
        for run in runs where run.type == "JPEG" || run.type == "RAW" && !isLarge {
            try await holdNext(run.type, from: run.positions.lowerBound + 30)
        }
        guard let photos = runs.first?.positions else { throw AppSceneDriver.Failure(description: "No run of 100 photos") }
        try await restedSteps(from: photos.lowerBound + 80)
        try await marks("Gallery", from: photos.lowerBound + 2)
        try await use(.grid)
        try await marks("Grid", from: photos.lowerBound + 20)
        try await clicks(from: photos.lowerBound + 30)
        try await filters()

        let rows = order.map { path, name, unit in
            let values = samples["\(path)|\(name)"]!
            return Row(path: path, name: name, unit: unit, value: Self.median(values), samples: values)
        }
        let screen = NSScreen.main, process = ProcessInfo.processInfo
        let document = Document(
            schemaVersion: 1, folder: store.sourceFolder?.lastPathComponent ?? "", files: store.items.count, startedAt: startedAt,
            seconds: Date().timeIntervalSince(startedAt),
            context: ["os": process.operatingSystemVersionString, "window": "\(window.frame.size)",
                      "scale": "\(window.backingScaleFactor)", "screen": "\(screen?.frame.size ?? .zero)",
                      "refresh": "\(screen?.maximumFramesPerSecond ?? 0)", "thermal": "\(process.thermalState.rawValue)",
                      "lowPower": "\(process.isLowPowerModeEnabled)", "active": "\(NSApp.isActive)"],
            rows: rows)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(document)
    }

    // MARK: Actions

    private func holdNext(_ type: String, from position: Int) async throws {
        let presses = 42, interval = 1.0 / 30
        for pass in 0..<3 {
            isWarmUp = pass == 0
            store.setIndex(store.visibleIndices[position])
            try await wait("photo \(position)") { self.isSharp }
            await pause(900)
            busy.removeAll(keepingCapacity: true)
            var posted: [Double] = [], shown: [Double] = [], counts: [Double] = []
            let start = store.currentIndex
            // The commit that shows each press.
            afterBusy = { [unowned self] end in
                let steps = store.visibleIndices.firstIndex(of: store.currentIndex)! - store.visibleIndices.firstIndex(of: start)!
                while shown.count < min(steps, posted.count) { shown.append(end - posted[shown.count]) }
            }
            // Late calls coalesce, as key repeats do.
            let timer = Timer(timeInterval: interval, repeats: true) { _ in
                MainActor.assumeIsolated {
                    guard counts.count <= presses else { return }
                    counts.append(Self.instructions)
                    guard posted.count < presses else { return }
                    posted.append(Self.now)
                    self.key("\u{F703}", 124, [.numericPad, .function], isRepeat: posted.count > 1)
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            defer { timer.invalidate() }
            try await wait("\(presses) presses") { counts.count > presses }
            await pause(250)
            afterBusy = nil
            guard shown.count == presses else {
                throw AppSceneDriver.Failure(description: "\(shown.count) of \(presses) presses moved")
            }
            let edges = posted + [posted.last! + interval * 1000]
            let work = zip(edges, edges.dropFirst()).map { self.work(from: $0, to: $1) }
            let name = "\(type) held at 30/s"
            add("step", "\(name): work per press", "ms", Self.median(work))
            add("step", "\(name): instructions per press", "M", Self.median(zip(counts, counts.dropFirst()).map { $1 - $0 }))
            add("step", "\(name): longest main block", "ms", longestBlock(from: posted[0], to: edges.last!))
            add("step", "\(name): press to its commit, middle", "ms", Self.median(shown))
            add("step", "\(name): press to its commit, worst", "ms", shown.max()!)
        }
    }

    /// One press after a rest. Info's text and chart follow a tenth of a second later.
    private func restedSteps(from position: Int) async throws {
        store.setIndex(store.visibleIndices[position])
        try await wait("photo \(position)") { self.isSharp }
        await pause(900)
        for sample in 0..<6 {
            isWarmUp = sample == 0
            let index = store.currentIndex
            try await take("Step from rest", length: 1_000, details: true, goal: { self.store.currentIndex != index && self.isSharp }) {
                self.key("\u{F703}", 124, [.numericPad, .function])
            }
        }
    }

    /// Yes on one photo after another; each take ends after the save it causes.
    private func marks(_ view: String, from position: Int) async throws {
        store.setIndex(store.visibleIndices[position])
        try await wait("photo \(position)") { self.isSharp }
        await pause(700)
        for sample in 0..<4 {
            isWarmUp = sample == 0
            let index = store.currentIndex
            try await take("Yes in \(view)", length: 1_000, details: true, goal: {
                self.store.items[index].rating == .yes && self.store.currentIndex != index && self.isSharp
            }) { self.key("f", 3) }
            try await savesFinished()
        }
        guard view == "Gallery" else { return }
        for sample in 0..<4 {
            isWarmUp = sample == 0
            let first = store.currentIndex
            key("f", 3)
            try await wait("the first Yes") { self.store.currentIndex != first }
            let second = store.currentIndex, isSaving = { self.store.activePersistenceSaveCount > 0 }
            try await take("Yes during a save", length: 1_000, details: true, goal: {
                self.store.items[second].rating == .yes && self.store.currentIndex != second && self.isSharp
            }, when: isSaving) { self.key("f", 3) }
            try await savesFinished()
        }
    }

    private func clicks(from position: Int) async throws {
        store.setIndex(store.visibleIndices[position])
        await pause(700)
        for sample in 0..<4 {
            isWarmUp = sample == 0
            let index = store.visibleIndices[position + (sample % 2 == 0 ? 2 : 1)]
            // What the tile's button does. A mouse event could bring the app forward.
            try await take("Grid click", length: 500, goal: { self.store.currentIndex == index }) {
                GridCellActions(store: self.store, index: index).selectPhoto(modifiers: [])
            }
        }
    }

    private func filters() async throws {
        let all = store.visibleIndices.count
        guard let type = Set(store.items.map(\.fileTypeLabel)).sorted().last else { return }
        for sample in 0..<4 {
            isWarmUp = sample == 0
            await pause(300)
            try await take("Filter on", length: 500, goal: { self.store.visibleIndices.count < all }) {
                self.store.filter.excludedTypes = [type]
            }
            await pause(300)
            try await take("Filter off", length: 500, goal: { self.store.visibleIndices.count == all }) {
                self.store.filter.excludedTypes = []
            }
        }
    }

    // MARK: Measuring

    /// Runs `action` on the main run loop, as soon as `condition` holds, and
    /// follows the main thread for `length` milliseconds.
    private func take(_ name: String, length: Double, details: Bool = false, goal: @escaping () -> Bool,
                      when condition: @escaping () -> Bool = { true }, _ action: @escaping () -> Void) async throws {
        busy.removeAll(keepingCapacity: true)
        var start = 0.0, before = 0.0, reached: Double?
        afterBusy = { end in if start > 0, reached == nil, goal() { reached = end } }
        onTurn = { [unowned self] in
            guard condition() else { return }
            onTurn = nil
            start = Self.now
            before = Self.instructions
            action()
        }
        CFRunLoopWakeUp(CFRunLoopGetMain())
        try await wait("the moment for \(name)") { start > 0 }
        await pause(length + 60)
        for _ in 0..<100 where reached == nil { await pause(50) }
        afterBusy = nil
        guard let reached else { throw AppSceneDriver.Failure(description: "\(name): nothing changed in 5 seconds") }
        let end = start + length, path = ["Step": "step", "Yes": "mark", "Grid": "click"][name.prefix { $0 != " " }] ?? "filter"
        add(path, "\(name): shown", "ms", reached - start)
        add(path, "\(name): longest main block", "ms", longestBlock(from: start, to: end))
        add(path, "\(name): main-thread work", "ms", work(from: start, to: end))
        add(path, "\(name): instructions", "M", (busy.last { $0.start < end }?.instructions ?? before) - before)
        guard details else { return }
        add(path, "\(name): longest main block, 0.1 to 1 s", "ms", longestBlock(from: start + 100, to: end))
        add(path, "\(name): main-thread work, 0.1 to 1 s", "ms", work(from: start + 100, to: end))
        let after = busy.last { $0.start < start + 100 }?.instructions ?? before
        add(path, "\(name): instructions, 0.1 to 1 s", "M", (busy.last { $0.start < end }?.instructions ?? after) - after)
    }

    private func work(from start: Double, to end: Double) -> Double {
        busy.reduce(0) { $0 + max(0, min(end, $1.end) - max(start, $1.start)) }
    }

    private func longestBlock(from start: Double, to end: Double) -> Double {
        busy.filter { $0.start < end && $0.end > start }.map { $0.end - max(start, $0.start) }.max() ?? 0
    }

    private func add(_ path: String, _ name: String, _ unit: String, _ value: Double) {
        guard !isWarmUp else { return }
        let key = "\(path)|\(name)"
        if samples[key] == nil { order.append((path, name, unit)) }
        samples[key, default: []].append(value)
    }

    private static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted(), middle = sorted.count / 2
        return sorted.isEmpty ? 0 : sorted.count.isMultiple(of: 2) ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
    }

    private static var now: Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e6 }

    /// Millions of instructions this thread has run. Unlike time, they hardly change with the Mac's load.
    private static var instructions: Double {
        var values: [UInt64] = [0, 0]
        _ = values.withUnsafeMutableBytes { counts?(1, $0.baseAddress!, 16) }
        return Double(values[0]) / 1e6
    }
    private typealias SelfCounts = @convention(c) (Int32, UnsafeMutableRawPointer, Int) -> Int32
    private static let counts = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "thread_selfcounts")
        .map { unsafeBitCast($0, to: SelfCounts.self) }

    // MARK: Helpers

    /// The longest stretch of each photo type, longest first.
    private func runs() -> [(type: String, positions: Range<Int>)] {
        let types = store.visibleIndices.map { store.items[$0].fileTypeLabel }
        var longest: [String: Range<Int>] = [:], start = 0
        for position in 1...types.count where position == types.count || types[position] != types[start] {
            if position - start > (longest[types[start]]?.count ?? 0) { longest[types[start]] = start..<position }
            start = position
        }
        return longest.filter { $0.value.count >= 100 }.sorted { $0.value.count > $1.value.count }.map { ($0.key, $0.value) }
    }

    /// Grid shows no large photo.
    private var isSharp: Bool { store.viewMode == .grid || store.currentPhotoRepresentation == .preview }

    private func use(_ mode: ViewMode) async throws {
        store.viewMode = mode
        await pause(600)
    }

    private func savesFinished() async throws {
        try await wait("the save") { self.store.activePersistenceSaveCount == 0 }
        await pause(150)
    }

    private func pause(_ milliseconds: Double) async {
        try? await Task.sleep(for: .microseconds(Int(milliseconds * 1000)), tolerance: .zero)
    }

    private func wait(_ what: String, _ condition: () -> Bool) async throws {
        for _ in 0..<2_000 {
            if condition() { return }
            await pause(5)
        }
        throw AppSceneDriver.Failure(description: "Timed out: \(what)")
    }

    /// Through the app's own queue and dispatch, to its key monitor. The keyboard is not involved.
    private func key(_ characters: String, _ code: UInt16, _ modifiers: NSEvent.ModifierFlags = [], isRepeat: Bool = false) {
        guard let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: characters,
            charactersIgnoringModifiers: characters, isARepeat: isRepeat, keyCode: code) else { return }
        NSApp.postEvent(event, atStart: false)
    }
}
#endif
