import AppKit
import os
import SwiftUI
import XCTest
@testable import Louppe

/// How Louppe feels: input to pixels, and main-thread work per frame, in the
/// composed window. Tests/run_feel_tests.sh runs it; Docs/SPEED_TESTS.md
/// explains the rows. An offscreen window has no vsync and no GPU cost, so a
/// frame here is the main thread's share of one, never proof of a frame rate.
@MainActor
final class LouppeSpeedFeelTests: XCTestCase {
    /// Synchronous on purpose: the driver runs the main run loop itself, which
    /// a main-actor job could not do without blocking every other one.
    func testFeel() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let folder = environment["LOUPPE_FEEL_FOLDER"], let output = environment["LOUPPE_FEEL_OUTPUT"] else {
            throw XCTSkip("Run Tests/run_feel_tests.sh")
        }
        let paths = Set((environment["LOUPPE_FEEL_PATHS"] ?? FeelRun.allPaths.joined(separator: ","))
            .split(separator: ",").map(String.init))
        XCTAssertTrue(paths.isSubset(of: FeelRun.allPaths), "Unknown path in LOUPPE_FEEL_PATHS")
        let run = try FeelRun(folder: URL(fileURLWithPath: folder, isDirectory: true), paths: paths,
                              quick: environment["LOUPPE_FEEL_MODE"] != "full",
                              checkImages: environment["LOUPPE_FEEL_IMAGES"].map { URL(fileURLWithPath: $0) })
        defer { run.finish() }
        do {
            try run.all()
        } catch {
            // XCTest reports the last error the cleanup swallowed, not this one.
            print("FEEL failed: \(error)")
            throw error
        }
        try run.write(to: URL(fileURLWithPath: output))
    }
}

// MARK: - Clock

/// Times the main thread between waking and sleeping again. The end is stamped
/// after Core Animation's commit, so layout, SwiftUI updates and the commit
/// count and the probes that follow do not.
@MainActor
private final class FeelClock {
    struct Busy { let start: Double; let end: Double }

    private(set) var busy: [Busy] = []
    private var wokeAt: Double?
    private var observers: [CFRunLoopObserver] = []
    /// Runs after each busy interval, outside the measured time.
    var afterBusy: ((Double) -> Void)?

    static var now: Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e6 }

    init() {
        func observe(_ activity: CFRunLoopActivity, order: Int, _ body: @escaping @MainActor () -> Void) {
            let observer = CFRunLoopObserverCreateWithHandler(nil, activity.rawValue, true, order) { _, _ in
                MainActor.assumeIsolated { body() }
            }!
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
            observers.append(observer)
        }
        observe([.entry, .afterWaiting], order: .min) { [unowned self] in if wokeAt == nil { wokeAt = Self.now } }
        observe([.beforeWaiting, .exit], order: .max) { [unowned self] in
            guard let start = wokeAt else { return }
            let end = Self.now
            wokeAt = nil
            busy.append(Busy(start: start, end: end))
            afterBusy?(end)
        }
    }

    func stop() {
        observers.forEach(CFRunLoopObserverInvalidate)
        observers = []
    }

    func forget() { busy.removeAll(keepingCapacity: true) }

    func run(milliseconds: Double) {
        let deadline = Self.now + milliseconds
        while Self.now < deadline {
            CFRunLoopRunInMode(.defaultMode, max(0.0005, (deadline - Self.now) / 1000), false)
        }
    }

    /// False on timeout. `condition` is evaluated between busy intervals.
    @discardableResult
    func run(until condition: @escaping () -> Bool, timeout: Double) -> Bool {
        let deadline = Self.now + timeout
        var met = condition()
        let previous = afterBusy
        afterBusy = { end in
            previous?(end)
            if !met, condition() { met = true; CFRunLoopStop(CFRunLoopGetMain()) }
        }
        while !met, Self.now < deadline {
            // Short slices: a condition may depend on a worker that never wakes main.
            CFRunLoopRunInMode(.defaultMode, 0.05, false)
            if !met { met = condition() }
        }
        afterBusy = previous
        return met
    }

    /// Calls `body` on the main run loop every `interval`; late calls coalesce, as input does.
    /// `asEvents` calls it between two runs of the loop, where AppKit dispatches an event.
    func tick(every interval: Double, asEvents: Bool = false, until finished: @escaping () -> Bool, _ body: @escaping (Double) -> Void) {
        var isDue = false
        let timer = CFRunLoopTimerCreateWithHandler(nil, CFAbsoluteTimeGetCurrent() + interval / 1000,
                                                    interval / 1000, 0, 0) { _ in
            MainActor.assumeIsolated {
                if asEvents { isDue = true } else { body(Self.now) }
                if isDue || finished() { CFRunLoopStop(CFRunLoopGetMain()) }
            }
        }!
        CFRunLoopAddTimer(CFRunLoopGetMain(), timer, .commonModes)
        while !finished() {
            CFRunLoopRunInMode(.defaultMode, 1, false)
            guard isDue else { continue }
            isDue = false
            wokeAt = Self.now
            body(Self.now)
        }
        CFRunLoopTimerInvalidate(timer)
    }

    /// Main-thread work inside each [edge, next edge) window.
    func work(between edges: [Double]) -> [Double] {
        var result: [Double] = []
        var index = 0
        for (start, end) in zip(edges, edges.dropFirst()) {
            while index < busy.count, busy[index].end <= start { index += 1 }
            var total = 0.0, cursor = index
            while cursor < busy.count, busy[cursor].start < end {
                total += min(end, busy[cursor].end) - max(start, busy[cursor].start)
                cursor += 1
            }
            result.append(total)
        }
        return result
    }
}

// MARK: - Process counters

private enum FeelProcess {
    static var footprintMB: Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : .nan
    }

    static var cpuSeconds: Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        func seconds(_ time: timeval) -> Double { Double(time.tv_sec) + Double(time.tv_usec) / 1e6 }
        return seconds(usage.ru_utime) + seconds(usage.ru_stime)
    }
}

// MARK: - Window

/// On the main screen, as in use, but fully transparent, behind every window and
/// deaf to the pointer; it never takes focus. For pictures, which need an opaque
/// window, it moves beside every screen.
private final class FeelWindow: NSWindow {
    private static let isPictured = ProcessInfo.processInfo.environment["LOUPPE_FEEL_IMAGES"] != nil

    override init(contentRect: NSRect, styleMask style: NSWindow.StyleMask, backing: NSWindow.BackingStoreType, defer flag: Bool) {
        super.init(contentRect: contentRect, styleMask: style, backing: backing, defer: flag)
        ignoresMouseEvents = true
        if !Self.isPictured { super.alphaValue = 0 }
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override var alphaValue: CGFloat { get { super.alphaValue } set {} }
    /// Asked for once: AppKit wants both for every view it lays out, and with two
    /// screens `NSScreen.main` asks the window server each time.
    private static let home = NSScreen.main
    private static let scale = home?.backingScaleFactor ?? 2
    override var screen: NSScreen? { Self.home }
    override var backingScaleFactor: CGFloat { Self.scale }
    override var occlusionState: NSWindow.OcclusionState { [.visible] }

    private func placed(_ frame: NSRect) -> NSRect {
        NSRect(origin: Self.isPictured ? NSPoint(x: -20_000, y: -20_000) : Self.home?.frame.origin ?? .zero, size: frame.size)
    }

    override func setFrame(_ frameRect: NSRect, display flag: Bool) { super.setFrame(placed(frameRect), display: flag) }
    override func setFrameOrigin(_ point: NSPoint) { super.setFrameOrigin(placed(frame).origin) }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { placed(frameRect) }
}

/// The window server's own pictures of the window during a hold, one per 60 Hz
/// refresh for a second. Taking them slows the hold: never read its times.
private final class FeelStrip: @unchecked Sendable {
    private static let count = 60
    private let lock = NSLock()
    private var pictures: [(time: Double, image: CGImage)] = []
    private let done = DispatchSemaphore(value: 0)

    @MainActor
    init(_ window: NSWindow) {
        // As in OffscreenCapture, at one pixel a point.
        typealias Create = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        let create = unsafeBitCast(dlsym(dlopen(nil, RTLD_NOW), "CGWindowListCreateImage"), to: Create.self)
        let number = UInt32(window.windowNumber)
        Thread.detachNewThread { [self] in
            let start = FeelClock.now + 300
            for index in 0..<Self.count {
                Thread.sleep(forTimeInterval: max(0, start + Double(index) * 1000 / 60 - FeelClock.now) / 1000)
                let time = FeelClock.now
                guard let image = create(.null, 1 << 3, number, 1 | 1 << 4)?.takeRetainedValue() else { continue }
                lock.withLock { pictures.append((time, image)) }
            }
            done.signal()
        }
    }

    /// A contact sheet, left to right, with the milliseconds since the first picture.
    @MainActor
    func write(_ name: String, to folder: URL) throws {
        done.wait()
        let pictures = lock.withLock { self.pictures }
        guard let first = pictures.first else { throw FeelError(description: "The window server returned no picture") }
        let columns = 6, width = 480, height = width * first.image.height / first.image.width
        let rows = (pictures.count + columns - 1) / columns
        let sheet = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: columns * width, pixelsHigh: rows * (height + 20), bitsPerSample: 8,
                                     samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: sheet)
        for (index, picture) in pictures.enumerated() {
            let origin = NSPoint(x: index % columns * width, y: (rows - 1 - index / columns) * (height + 20))
            NSImage(cgImage: picture.image, size: .zero).draw(in: NSRect(x: origin.x + 2, y: origin.y, width: Double(width) - 4, height: Double(height)))
            "\(Int(picture.time - first.time)) ms".draw(at: NSPoint(x: origin.x + 4, y: origin.y + Double(height) + 2), withAttributes: [.foregroundColor: NSColor.red])
        }
        try sheet.representation(using: .png, properties: [:])!
            .write(to: folder.appendingPathComponent(name.replacingOccurrences(of: "/", with: " per ") + ".png"))
    }
}

// MARK: - Results

private struct FeelRow: Codable {
    let path: String
    let name: String
    let unit: String
    /// What compare_feel.py compares: one number per process run.
    let value: Double
    let samples: [Double]
}

private struct FeelDocument: Codable {
    let schemaVersion: Int
    let folder: String
    let files: Int
    let mode: String
    let startedAt: Date
    let seconds: Double
    let context: [String: String]
    let rows: [FeelRow]
    let frames: [String: [Double]]
}

private struct FeelError: Error, CustomStringConvertible { let description: String }

// MARK: - Run

@MainActor
private final class FeelRun {
    static let allPaths = ["open", "scroll", "pointer", "step", "zoom", "mark", "cull", "filter", "view"]
    static let frameMS = 1000.0 / 120

    private let folder: URL
    private let paths: Set<String>
    private let quick: Bool
    private let checkImages: URL?
    private let clock = FeelClock()
    /// Names each measured stretch in Instruments, so a trace can be read row by row.
    private let signposter = OSSignposter(subsystem: "com.alexandermarkin.louppe", category: "Feel")
    private let scratch: URL
    private let suite = "LouppeFeel-\(UUID().uuidString)"
    private let defaults: UserDefaults
    private let startedAt = Date()
    private var store: SessionStore!
    private var window: FeelWindow!
    private var rows: [FeelRow] = []
    private var pending: [(path: String, name: String, unit: String)] = []
    private var samples: [String: [Double]] = [:]
    private var frames: [String: [Double]] = [:]
    private var images = 0
    private var settling = 0.0

    init(folder: URL, paths: Set<String>, quick: Bool, checkImages: URL?) throws {
        self.folder = folder
        self.paths = paths
        self.quick = quick
        self.checkImages = checkImages
        scratch = FileManager.default.temporaryDirectory.appendingPathComponent("feel-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defaults = UserDefaults(suiteName: suite)!
        defaults.set(true, forKey: CameraQualityWarningPreferences.Keys.isEnabled)
        defaults.set(true, forKey: CameraQualityWarningPreferences.Keys.isHighlightClippingEnabled)
        defaults.set(true, forKey: CameraQualityWarningPreferences.Keys.isShadowClippingEnabled)
        TileEvidence.mountsMarkers = ProcessInfo.processInfo.environment["LOUPPE_FEEL_MARKERS"] == "1"
        TileEvidence.rendered = [:]
        NSApplication.shared.appearance = NSAppearance(named: .darkAqua)
    }

    func finish() {
        if store != nil { try? close() }
        clock.stop()
        TileEvidence.mountsMarkers = true
        TileEvidence.rendered = nil
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: scratch)
        if let caches = RebuildableCacheLocation.root { try? FileManager.default.removeItem(at: caches) }
    }

    func all() throws {
        for (name, body) in [("open", openings), ("scroll", scrolling), ("pointer", scrollingUnderPointer), ("step", stepping), ("zoom", zooming),
                             ("mark", marking), ("cull", culling), ("filter", filtering), ("view", switchingViews)] {
            let start = FeelClock.now
            try body()
            print(String(format: "FEEL %@ took %.1f s, settling %.1f s", name, (FeelClock.now - start) / 1000, settling / 1000))
            settling = 0
        }
        clock.run(milliseconds: 3_000)
        add("memory", "after returning to idle", "MB", FeelProcess.footprintMB)
    }

    // MARK: Recording

    private func add(_ path: String, _ name: String, _ unit: String, _ value: Double) {
        let key = "\(path)|\(name)"
        if samples[key] == nil { pending.append((path, name, unit)) }
        samples[key, default: []].append(value)
    }

    private static func percentile(_ values: [Double], _ fraction: Double) -> Double {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return .nan }
        if fraction == 0.5, sorted.count.isMultiple(of: 2) {
            return (sorted[sorted.count / 2 - 1] + sorted[sorted.count / 2]) / 2
        }
        return sorted[max(0, Int((Double(sorted.count) * fraction).rounded(.up)) - 1)]
    }

    func write(to output: URL) throws {
        rows = pending.map { path, name, unit in
            let values = samples["\(path)|\(name)"]!
            return FeelRow(path: path, name: name, unit: unit, value: Self.percentile(values, 0.5), samples: values)
        }
        let screen = NSScreen.main
        let document = FeelDocument(
            schemaVersion: 1, folder: folder.lastPathComponent, files: store.items.count,
            mode: quick ? "quick" : "full", startedAt: startedAt, seconds: Date().timeIntervalSince(startedAt),
            context: ["os": ProcessInfo.processInfo.operatingSystemVersionString,
                      "window": "\(window.frame.size)", "scale": "\(window.backingScaleFactor)",
                      "screen": "\(screen?.frame.size ?? .zero)", "refresh": "\(screen?.maximumFramesPerSecond ?? 0)",
                      "thermal": "\(ProcessInfo.processInfo.thermalState.rawValue)",
                      "tileMarkers": "\(TileEvidence.mountsMarkers)",
                      "lowPower": "\(ProcessInfo.processInfo.isLowPowerModeEnabled)"],
            rows: rows, frames: frames)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        encoder.nonConformingFloatEncodingStrategy = .convertToString(positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
        try encoder.encode(document).write(to: output, options: .atomic)
    }

    private func signposted<Result>(_ name: String, _ body: () throws -> Result) rethrows -> Result {
        let state = signposter.beginInterval("Feel", "\(name, privacy: .public)")
        defer { signposter.endInterval("Feel", state) }
        return try body()
    }

    /// Performs `action` as a run-loop event and times each goal from it. A goal
    /// counts from the commit that made it true.
    @discardableResult
    private func take(_ path: String, _ name: String, settles: Bool = true, tail: Double = 0, timeout: Double = 30_000,
                      goals: [(String, () -> Bool)], _ action: @escaping () -> Void) throws -> [String: Double] {
        if settles { settle() }
        clock.forget()
        var reached: [String: Double] = [:]
        var start = 0.0, firstCommit: Double?
        let cpu = FeelProcess.cpuSeconds
        clock.afterBusy = { end in
            guard start > 0 else { return }
            if firstCommit == nil { firstCommit = end }
            for (goal, isMet) in goals where reached[goal] == nil && isMet() { reached[goal] = end - start }
        }
        CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) {
            MainActor.assumeIsolated { start = FeelClock.now; action() }
        }
        CFRunLoopWakeUp(CFRunLoopGetMain())
        let done = signposted(name) {
            let done = clock.run(until: { reached.count == goals.count && firstCommit != nil }, timeout: timeout)
            clock.run(milliseconds: tail)
            return done
        }
        clock.afterBusy = nil
        guard done else {
            let missing = goals.map(\.0).filter { reached[$0] == nil }
            image("timeout")
            throw FeelError(description: "\(path)/\(name): never reached \(missing.joined(separator: ", "))")
        }
        for (goal, _) in goals { add(path, "\(name) → \(goal)", "ms", reached[goal]!) }
        // The interval holding the action starts before it, never with other work.
        let work = clock.busy.filter { $0.end > start }.map { $0.end - max(start, $0.start) }
        add(path, "\(name), longest main block", "ms", work.max() ?? 0)
        add(path, "\(name), CPU", "s", FeelProcess.cpuSeconds - cpu)
        return reached
    }

    /// Waits for a quiet main thread, not for background sweeps, which a person does not wait for either.
    private func settle() {
        let began = FeelClock.now
        let deadline = began + (quick ? 1_000 : 2_000)
        defer { settling += FeelClock.now - began }
        repeat {
            clock.forget()
            clock.run(milliseconds: 250)
        } while clock.busy.contains { $0.end - $0.start > 2 } && FeelClock.now < deadline
    }

    private func wait(_ what: String, timeout: Double = 30_000, until condition: @escaping () -> Bool) throws {
        guard clock.run(until: condition, timeout: timeout) else {
            image("timeout")
            throw FeelError(description: "Timed out waiting for \(what)")
        }
    }

    /// Runs async store work while the main run loop keeps turning.
    private func drain(_ what: String, timeout: Double = 30_000, _ body: @escaping @MainActor () async -> Void) throws {
        var finished = false
        Task { @MainActor in await body(); finished = true }
        try wait(what, timeout: timeout) { finished }
    }

    /// A layout check. It cannot draw Gallery's photo, which lives in a layer surface, or its label colors.
    private func image(_ name: String) {
        guard let checkImages, let frame = window?.contentView?.superview,
              let bitmap = frame.bitmapImageRepForCachingDisplay(in: frame.bounds) else { return }
        frame.cacheDisplay(in: frame.bounds, to: bitmap)
        images += 1
        let file = String(format: "%@-%02d-%@.png", folder.lastPathComponent, images, name)
        try? bitmap.representation(using: .png, properties: [:])?.write(to: checkImages.appendingPathComponent(file))
    }

    // MARK: What is on screen

    private weak var cachedBrowser: ReviewCollectionDocument?
    private weak var cachedGrid: ReviewCollectionDocument?
    private weak var cachedPhoto: NSView?

    private func descendants(of view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }

    private func isShown(_ view: NSView?) -> Bool { view?.window === window && view?.isHiddenOrHasHiddenAncestor == false }

    private func collection(browser: Bool) -> ReviewCollectionDocument? {
        let cached = browser ? cachedBrowser : cachedGrid
        if isShown(cached) { return cached }
        guard let content = window.contentView else { return nil }
        let found = descendants(of: content).compactMap { $0 as? ReviewCollectionDocument }.first {
            isShown($0) && ($0.enclosingScrollView!.frame.width <= BrowserView.width + 1) == browser
        }
        if browser { cachedBrowser = found } else { cachedGrid = found }
        return found
    }

    private var browser: ReviewCollectionDocument? { collection(browser: true) }
    private var grid: ReviewCollectionDocument? { collection(browser: false) }

    /// Every tile in view last rendered with pixels. Reads the projection, not
    /// the view tree, because marker views are off (see `TileEvidence`).
    /// With `index`, that item's tile has to be among them.
    private func isFilled(_ document: ReviewCollectionDocument?, around index: Int? = nil) -> Bool {
        guard let document, let projection = document.projection, let geometry = document.geometry,
              let rendered = TileEvidence.rendered else { return false }
        let items = store.openingSession?.items ?? store.items
        var tiles = 0, reached = index == nil
        for element in geometry.elements(in: document.visibleRect, projection: projection) {
            guard case .item(let position) = element.key else { continue }
            let shown = projection.entries[position].index
            guard items.indices.contains(shown), rendered[items[shown].contentRevision] == true else { return false }
            reached = reached || shown == index
            tiles += 1
        }
        return tiles > 0 && reached
    }

    /// The fitted photo's drag overlay exists only around drawn pixels.
    private var hasPhotoPixels: Bool {
        if isShown(cachedPhoto) { return true }
        guard let content = window.contentView else { return false }
        cachedPhoto = descendants(of: content).first {
            String(describing: type(of: $0)).contains("FittedImage") && isShown($0)
        }
        return cachedPhoto != nil
    }

    private var isSharp: Bool { store.currentPhotoRepresentation == .preview }
    private var isStandIn: Bool { store.currentPhotoRepresentation != nil && hasPhotoPixels }

    // MARK: Input

    private func key(_ characters: String, _ code: UInt16, _ modifiers: NSEvent.ModifierFlags = [], isARepeat: Bool = false) {
        NSApp.sendEvent(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: characters,
            charactersIgnoringModifiers: characters, isARepeat: isARepeat, keyCode: code)!)
    }

    private func pressNext(isARepeat: Bool = false) {
        key("\u{F703}", 124, [.numericPad, .function], isARepeat: isARepeat)
    }

    private func wheel(_ scroll: NSScrollView, y: Int, phase: CGScrollPhase, underPointer: Bool) {
        if underPointer {
            let point = scroll.convert(CGPoint(x: 100, y: scroll.bounds.midY), to: nil)
            return NSApp.sendEvent(SelectionInteractionFixture.wheelEvent(in: window, at: point, y: y, phase: phase))
        }
        let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                            wheel1: Int32(y), wheel2: 0, wheel3: 0)!
        event.timestamp = DispatchTime.now().uptimeNanoseconds
        event.flags = []
        event.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase.rawValue))
        event.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(window.windowNumber))
        event.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(window.windowNumber))
        scroll.scrollWheel(with: NSEvent(cgEvent: event)!)
    }

    private func recordFrames(_ path: String, _ name: String, _ edges: [Double]) {
        let work = clock.work(between: edges)
        frames["\(path)|\(name)"] = work
        add(path, "\(name), work per frame, median", "ms", Self.percentile(work, 0.5))
        add(path, "\(name), work per frame, p95", "ms", Self.percentile(work, 0.95))
        add(path, "\(name), work per frame, max", "ms", work.max() ?? 0)
        add(path, "\(name), frames over 8.3 ms", "%", 100 * Double(work.count { $0 > 1000.0 / 120 }) / Double(max(1, work.count)))
        add(path, "\(name), frames over 16.7 ms", "%", 100 * Double(work.count { $0 > 1000.0 / 60 }) / Double(max(1, work.count)))
    }

    // MARK: Open

    private func mount() {
        store = SessionStore(
            persistence: SessionPersistence(backupDirectory: scratch.appendingPathComponent("backups")),
            operationJournalDirectory: scratch.appendingPathComponent("journal"),
            reviewDefaults: defaults, usageCountsSender: nil,
            pinnedFolders: PinnedFoldersStore(storageDirectory: scratch.appendingPathComponent("pins"), observesSystemChanges: false),
            archiveNavigationPersistence: ArchiveNavigationPersistence(fileURL: scratch.appendingPathComponent("navigation.json")))
        window = FeelWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 1100, height: 700),
                            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        // The same colors whatever the Mac is set to.
        window.appearance = NSAppearance(named: .darkAqua)
        let controller = NSHostingController(rootView: RootView(store: store)
            .defaultAppStorage(defaults).localizedInterface()
            .background(Color.appBackground).tint(Color.louppeAccent).toggleStyle(LouppeToggleStyle()))
        controller.sceneBridgingOptions = [.toolbars, .title]
        window.contentViewController = controller
        window.setFrameOrigin(.zero)
        window.orderBack(nil)
        SessionKeyMonitorTestProbe.overrideKeyWindow(with: window)
    }

    private func close() throws {
        let store = self.store!
        try drain("the last save") {
            store.beginTerminationPreparation()
            _ = await store.saveSessionForTermination()
            await store.waitForPersistenceIdleForTesting()
            await ImagePipeline.shared.waitForPendingDiskWrites()
        }
        SessionKeyMonitorTestProbe.overrideKeyWindow(with: nil)
        window.orderOut(nil)
        window.contentViewController = nil
        window.close()
        self.store = nil
        window = nil
        clock.run(milliseconds: 300)
    }

    private func removeSidecars(from folder: URL) throws {
        for name in try FileManager.default.contentsOfDirectory(atPath: folder.path)
        where name.hasPrefix(SessionConstants.sidecarName) {
            try FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
    }

    private func open(_ name: String?, folder other: URL? = nil) throws {
        let folder = other ?? self.folder
        ImagePipeline.shared.dropMemoryCachesForTesting()
        mount()
        clock.run(milliseconds: 500)
        let action = { self.store.openFolder(folder) }
        let isReady = { if case .ready = self.store.phase { true } else { false } }
        guard let name else {
            action()
            try wait("Ready", timeout: 120_000) { isReady() && self.isSharp && self.isFilled(self.browser) }
            return
        }
        try take("open", name, tail: 1_000, timeout: 120_000, goals: [
            ("first photo pixels", { self.hasPhotoPixels }),
            ("Browser filled", { self.isFilled(self.browser) }),
            ("Ready", isReady),
            ("Ready, sharp and filled", { isReady() && self.isSharp && self.isFilled(self.browser) })
        ], action)
    }

    private func openings() throws {
        try removeSidecars(from: folder)
        guard paths.contains("open") else { return try open(nil) }
        // Discarded: the first window in a process pays for frameworks, fonts
        // and symbols. One shoot is enough for that.
        var shoot = folder
        while let next = try FileManager.default.contentsOfDirectory(at: shoot, includingPropertiesForKeys: [.isDirectoryKey])
            .filter({ try $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true })
            .min(by: { $0.path < $1.path }) { shoot = next }
        try open(nil, folder: shoot)
        try close()
        try removeSidecars(from: shoot)
        let caches = RebuildableCacheLocation.root!
        for round in 0..<(quick ? 1 : 3) {
            if round > 0 { try close() }
            try removeSidecars(from: folder)
            if FileManager.default.fileExists(atPath: caches.path) { try FileManager.default.removeItem(at: caches) }
            // The app makes this folder once, at launch. Without it no thumbnail is saved for the reopenings.
            try FileManager.default.createDirectory(at: ImagePipeline.sharedDiskCacheRoot, withIntermediateDirectories: true)
            try open("no caches")
        }
        image("opened")
        for _ in 0..<(quick ? 2 : 5) {
            // The index is written after Ready; a reopen before that would not be warm.
            clock.run(milliseconds: 1_500)
            try close()
            try open("index and thumbnails cached")
        }
        clock.run(milliseconds: 2_000)
        add("memory", "after open", "MB", FeelProcess.footprintMB)
    }

    // MARK: Scroll

    private func use(_ mode: ViewMode) throws {
        guard store.viewMode != mode else { return }
        store.viewMode = mode
        try wait("\(mode)") { self.isFilled(mode == .grid ? self.grid : self.browser) }
    }

    /// Puts the scrolled tiles' thumbnails in the shared disk cache, not the
    /// memory cache. Decoding them takes most of a minute, so each build keeps
    /// the set its own first run wrote.
    private func prepareDiskThumbnails(_ items: [PhotoItem]) throws {
        let root = ImagePipeline.sharedDiskCacheRoot
        let kept = ProcessInfo.processInfo.environment["LOUPPE_FEEL_THUMBNAILS"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        if let kept, FileManager.default.fileExists(atPath: kept.path) {
            // One by one: the app may be writing thumbnails here at the same time.
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            for file in try FileManager.default.contentsOfDirectory(at: kept, includingPropertiesForKeys: nil) {
                let target = root.appendingPathComponent(file.lastPathComponent)
                if !FileManager.default.fileExists(atPath: target.path) { try? FileManager.default.copyItem(at: file, to: target) }
            }
        }
        defer {
            if let kept, !FileManager.default.fileExists(atPath: kept.path) {
                try? FileManager.default.createDirectory(at: kept.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? FileManager.default.copyItem(at: root, to: kept)
            }
        }
        let writer = ImagePipeline(testingDiskCacheRoot: ImagePipeline.sharedDiskCacheRoot)
        try drain("disk thumbnails", timeout: 180_000) {
            // The disk writer drops what it cannot queue, so feed it in small batches.
            for start in stride(from: 0, to: items.count, by: 16) {
                await Self.load(items[start..<min(start + 16, items.count)], from: writer)
                await writer.waitForPendingDiskWrites()
            }
        }
    }

    private static func load(_ items: ArraySlice<PhotoItem>, from pipeline: ImagePipeline) async {
        await withTaskGroup(of: Void.self) { group in
            for item in items { group.addTask { _ = await pipeline.thumbnail(for: item) } }
        }
    }

    private func scrollToTop(_ document: ReviewCollectionDocument) throws {
        let scroll = document.enclosingScrollView!
        scroll.contentView.scroll(to: .zero)
        scroll.reflectScrolledClipView(scroll.contentView)
        try wait("the top tiles") { self.isFilled(document) }
    }

    private func scrolling() throws {
        guard paths.contains("scroll") else { return }
        store.setIndex(store.visibleIndices[0])
        // Enough for the longest pass: three seconds at 6,000 pt/s over a six-column Grid.
        let scrolled = store.visibleIndices.prefix(700).map { store.items[$0] }
        try prepareDiskThumbnails(scrolled)
        for mode in [ViewMode.gallery, .grid] {
            try use(mode)
            guard let document = mode == .grid ? grid : browser else { throw FeelError(description: "No \(mode) collection") }
            let label = mode == .grid ? "Grid" : "Browser"
            for speed in [1_500.0, 6_000] {
                for cache in ["disk", "memory"] {
                    try scrollToTop(document)
                    ImagePipeline.shared.dropMemoryCachesForTesting()
                    if cache == "memory" {
                        try drain("memory thumbnails") { await Self.load(scrolled[...], from: .shared) }
                    }
                    settle()
                    try scroll(document, "\(label) \(Int(speed)) pt/s from \(cache)", speed: speed,
                               seconds: quick ? 1.5 : 3)
                }
            }
            image("\(label)-scrolled")
            try scrollToTop(document)
        }
        add("memory", "after scroll", "MB", FeelProcess.footprintMB)
    }

    /// The whole way of an event: through the app and the window to the tile
    /// under the pointer. The scroll rows send theirs to the scroll view.
    private func scrollingUnderPointer() throws {
        guard paths.contains("pointer") else { return }
        store.setIndex(store.visibleIndices[0])
        let scrolled = store.visibleIndices.prefix(700).map { store.items[$0] }
        try prepareDiskThumbnails(scrolled)
        for mode in [ViewMode.gallery, .grid] {
            try use(mode)
            guard let document = mode == .grid ? grid : browser else { throw FeelError(description: "No \(mode) collection") }
            for speed in [1_500.0, 6_000] {
                try scrollToTop(document)
                try drain("memory thumbnails") { await Self.load(scrolled[...], from: .shared) }
                settle()
                try scroll(document, "\(mode == .grid ? "Grid" : "Browser") \(Int(speed)) pt/s", speed: speed,
                           seconds: quick ? 1.5 : 3, path: "pointer")
            }
            try scrollToTop(document)
        }
    }

    private func scroll(_ document: ReviewCollectionDocument, _ name: String, speed: Double, seconds: Double, path: String = "scroll") throws {
        let underPointer = path == "pointer"
        let scroll = document.enclosingScrollView!
        let distance = min(speed * seconds, document.frame.height - scroll.contentView.bounds.height * 2)
        guard distance > speed / 2 else { throw FeelError(description: "\(name): the content is too short") }
        clock.forget()
        let cpu = FeelProcess.cpuSeconds
        var edges: [Double] = [], travelled = 0.0, sent = 0
        let origin = scroll.contentView.bounds.minY
        signposted(name) { clock.tick(every: Self.frameMS, asEvents: underPointer, until: { travelled >= distance }) { now in
            travelled += speed * (now - (edges.last ?? now - Self.frameMS)) / 1000
            edges.append(now)
            let delta = Int(travelled) - sent
            sent += delta
            self.wheel(scroll, y: -delta, phase: edges.count == 1 ? .began : .changed, underPointer: underPointer)
        } }
        // Fingers slow down before they lift; AppKit adds its own momentum to a gesture that ends at speed.
        let stopped = FeelClock.now
        var rested = 0, filled: Double?
        clock.tick(every: Self.frameMS, asEvents: underPointer, until: { rested >= 12 && filled != nil || FeelClock.now - stopped > 30_000 }) { now in
            if rested < 12 { self.wheel(scroll, y: -1, phase: .changed, underPointer: underPointer) }
            rested += 1
            if filled == nil, self.isFilled(document) { filled = now - stopped }
        }
        wheel(scroll, y: 0, phase: .ended, underPointer: underPointer)
        guard let filled else { throw FeelError(description: "\(name): tiles never filled") }
        XCTAssertEqual(scroll.contentView.bounds.minY - origin, Double(sent), accuracy: speed / 20, "\(name) did not travel as sent")
        recordFrames(path, name, edges)
        // The steadiest scroll row: fewer frames cannot hide the same work.
        add(path, "\(name), work per 1,000 pt", "ms", clock.work(between: [edges[0], stopped])[0] * 1000 / Double(sent))
        add(path, "\(name), stop → tiles filled", "ms", filled)
        add(path, "\(name), CPU", "s", FeelProcess.cpuSeconds - cpu)
    }

    // MARK: Step

    /// Each type's longest unbroken run in display order. The large folder keeps
    /// to JPEG: decoding does not depend on the folder's size, the rest of a step does.
    private func runs() -> [(type: String, positions: Range<Int>)] {
        var result: [String: Range<Int>] = [:]
        let order = store.visibleIndices
        var start = 0
        for position in 1...order.count {
            let type = store.items[order[start]].fileTypeLabel
            if position < order.count, store.items[order[position]].fileTypeLabel == type { continue }
            if (start..<position).count > (result[type]?.count ?? 0) { result[type] = start..<position }
            start = position
        }
        return result.filter { order.count < 5_000 || $0.key == "JPEG" }.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
    }

    private func show(_ position: Int) throws {
        store.setIndex(store.visibleIndices[position])
        try wait("photo \(position)") { self.isSharp }
    }

    /// A prefetch can be cancelled or evicted and is not asked for again, so step off the photo and back.
    private func showWithNextPrefetched(_ position: Int) throws {
        for _ in 0..<5 {
            try show(position)
            if clock.run(until: { self.isPrefetched(position + 1) }, timeout: 4_000) { return }
            print("FEEL no prefetch of the next photo after 4 s at position \(position); sharp \(isSharp)")
            try show(position - 1)
        }
        throw FeelError(description: "The photo after \(position) was never prefetched")
    }

    private func isPrefetched(_ position: Int) -> Bool {
        ImagePipeline.shared.cachedFullImage(for: store.items[store.visibleIndices[position]]) != nil
    }

    private func stepping() throws {
        guard paths.contains("step") else { return }
        try use(.gallery)
        for (type, positions) in runs() {
            guard positions.count >= 100 else { continue }
            for sample in 0..<(quick ? 3 : 6) {
                let position = positions.lowerBound + 2 + sample * 3
                try showWithNextPrefetched(position)
                try take("step", "\(type) next, prefetched", tail: 200,
                         goals: [("pixels", { self.isStandIn }), ("sharp", { self.isSharp })]) { self.pressNext() }
            }
            for sample in 0..<(quick ? 3 : 6) {
                let index = store.visibleIndices[positions.upperBound - 1 - sample * 5]
                try take("step", "\(type) jump, undecoded", tail: 200,
                         goals: [("pixels", { self.isStandIn }), ("sharp", { self.isSharp })]) { self.store.setIndex(index) }
            }
            try jumpWithoutBrowser(type, positions)
            // The fastest repeat most people set, and a common slower one.
            for (rate, interval) in [("30/s", 1000.0 / 30), ("13/s", 75)] {
                try show(positions.lowerBound + 30)
                settle()
                try holdNext("\(type) held at \(rate)", steps: 60, every: interval)
            }
            // Each jump lands before the last one, where nothing is decoded yet.
            for sample in 0..<(quick ? 3 : 6) {
                let position = positions.lowerBound + 78 - sample * 8, index = store.visibleIndices[position]
                try take("step", "\(type) jump back", goals: [
                    ("next photo ready", { self.isPrefetched(position + 1) }),
                    ("previous photo ready", { self.isPrefetched(position - 1) })
                ]) { self.store.setIndex(index) }
            }
            try stepAfterJumps(type, positions)
            if positions.allSatisfy({ ImagePipeline.decodesWholeImage(store.items[store.visibleIndices[$0]]) }) {
                try jumpWhileTilesLoad(type, positions)
            }
        }
        add("memory", "after steps", "MB", FeelProcess.footprintMB)
    }

    /// A jump, a pause until its neighbours are decoded, then one step. The
    /// jump needs five decodes. The next photo needs one more, the previous one
    /// three, because the window turns around. Any above that is a repeat.
    private func stepAfterJumps(_ type: String, _ positions: Range<Int>) throws {
        let steps = [("next", { self.pressNext() }), ("previous", { self.key("\u{F702}", 123, [.numericPad, .function]) })]
        for sample in 0..<(quick ? 2 : 4) {
            for (offset, step) in steps.enumerated() {
                let position = positions.upperBound - 8 - (sample * 2 + offset) * 9
                let before = ImagePipeline.shared.sourceDecodesForTesting.full
                try show(position)
                // The same pause for every build: JPEG XL needs some two seconds for all five.
                clock.run(milliseconds: 3_000)
                try take("step", "\(type) \(step.0) after a jump", goals: [("sharp", { self.isSharp })], step.1)
                waitForQuietDecodes()
                add("step", "\(type) \(step.0) after a jump, decodes", "", Double(ImagePipeline.shared.sourceDecodesForTesting.full - before))
            }
        }
    }

    /// No new full decode for longer than a neighbour usually waits for its turn.
    private func waitForQuietDecodes() {
        var last = -1
        while last != ImagePipeline.shared.sourceDecodesForTesting.full {
            last = ImagePipeline.shared.sourceDecodesForTesting.full
            clock.run(milliseconds: 1_200)
        }
    }

    /// Nothing is cached, so the tiles around the photo decode too. A JPEG XL
    /// tile decodes its whole photo and competes with the photo and the next one.
    private func jumpWhileTilesLoad(_ type: String, _ positions: Range<Int>) throws {
        for sample in 0..<(quick ? 3 : 6) {
            waitForQuietDecodes()
            try drain("disk writes") { await ImagePipeline.shared.waitForPendingDiskWrites() }
            for file in try FileManager.default.contentsOfDirectory(at: ImagePipeline.sharedDiskCacheRoot, includingPropertiesForKeys: nil) {
                try FileManager.default.removeItem(at: file)
            }
            ImagePipeline.shared.dropMemoryCachesForTesting()
            let position = sample.isMultiple(of: 2) ? positions.lowerBound + 20 + sample : positions.upperBound - 20 - sample
            let index = store.visibleIndices[position]
            try take("step", "\(type) jump, tiles undecoded", goals: [
                ("sharp", { self.isSharp }),
                ("next photo ready", { self.isPrefetched(position + 1) }),
                ("Browser filled", { self.isFilled(self.browser, around: index) })
            ]) { self.store.setIndex(index) }
        }
    }

    /// Without Browser no tile loads the thumbnail Gallery stands in with; it is only on disk.
    private func jumpWithoutBrowser(_ type: String, _ positions: Range<Int>) throws {
        let targets = (0..<(quick ? 3 : 6)).map { store.visibleIndices[positions.upperBound - 3 - $0 * 5] }
        let photos = targets.map { store.items[$0] }
        let writer = ImagePipeline(testingDiskCacheRoot: ImagePipeline.sharedDiskCacheRoot)
        try drain("stand-in thumbnails") {
            await Self.load(photos[...], from: writer)
            await writer.waitForPendingDiskWrites()
        }
        store.showBrowser = false
        defer { store.showBrowser = true }
        for target in targets {
            settle()
            ImagePipeline.shared.dropMemoryCachesForTesting()
            try take("step", "\(type) jump, Browser hidden", tail: 200,
                     goals: [("pixels", { self.isStandIn }), ("sharp", { self.isSharp })]) { self.store.setIndex(target) }
        }
    }

    private func holdNext(_ name: String, steps: Int, every interval: Double) throws {
        clock.forget()
        let cpu = FeelProcess.cpuSeconds
        let first = store.currentIndex
        var edges: [Double] = [], pressed = 0, shown = Set<Int>(), sharp = Set<Int>(), peakMB = 0.0
        var commits: [(time: Double, isBlank: Bool)] = []
        let strip = checkImages.map { _ in FeelStrip(window) }
        clock.afterBusy = { end in
            commits.append((end, !self.hasPhotoPixels))
            if self.isStandIn { shown.insert(self.store.currentIndex) }
            if self.isSharp { sharp.insert(self.store.currentIndex) }
        }
        signposted(name) { clock.tick(every: interval, until: { pressed == steps }) { now in
            edges.append(now)
            peakMB = max(peakMB, FeelProcess.footprintMB)
            self.pressNext(isARepeat: pressed > 0)
            pressed += 1
        } }
        let released = FeelClock.now
        try strip?.write(name, to: checkImages!)
        try wait("the last held photo") { self.isSharp }
        let settled = FeelClock.now
        clock.afterBusy = nil
        shown.remove(first)
        sharp.remove(first)
        let work = clock.work(between: edges)
        frames["step|\(name)"] = work
        add("step", "\(name), work per step, median", "ms", Self.percentile(work, 0.5))
        add("step", "\(name), work per step, p95", "ms", Self.percentile(work, 0.95))
        add("step", "\(name), work per step, max", "ms", work.max() ?? 0)
        add("step", "\(name), photos without pixels", "of \(steps)", Double(steps - shown.count))
        // What each display refresh finds: the last commit before it.
        let refreshes = Array(stride(from: edges[0], to: edges.last!, by: Self.frameMS))
        var next = 0, isBlank = false, blank = 0
        for refresh in refreshes {
            while next < commits.count, commits[next].time <= refresh { isBlank = commits[next].isBlank; next += 1 }
            if isBlank { blank += 1 }
        }
        let blanks = zip(commits, commits.dropFirst()).filter { $0.0.isBlank }.map { ($0.time, $1.time) }
        let perStep = zip(edges, edges.dropFirst()).map { start, end in
            blanks.reduce(0.0) { $0 + max(0, min(end, $1.1) - max(start, $1.0)) }
        }
        add("step", "\(name), blank frames at 120 Hz", "%", 100 * Double(blank) / Double(refreshes.count))
        add("step", "\(name), blank per step, median", "ms", Self.percentile(perStep, 0.5))
        add("step", "\(name), blank per step, p95", "ms", Self.percentile(perStep, 0.95))
        add("step", "\(name), photos never sharp", "of \(steps)", Double(steps - sharp.count))
        add("step", "\(name), release → sharp", "ms", settled - released)
        add("step", "\(name), CPU", "s", FeelProcess.cpuSeconds - cpu)
        clock.run(milliseconds: 2_000)
        add("step", "\(name), memory, peak", "MB", peakMB)
        add("step", "\(name), memory, 2 s later", "MB", FeelProcess.footprintMB)
    }

    // MARK: Zoom

    private func zooming() throws {
        guard paths.contains("zoom") else { return }
        try use(.gallery)
        let toActual = { self.key("s", 1) }
        let isActual = { self.store.isAtActualSize && self.store.currentPhotoRepresentation == .raw }
        let isFit = { !self.store.isAtActualSize && self.isSharp }
        for (type, positions) in runs() {
            guard positions.count >= 100 else { continue }
            for sample in 0..<(quick ? 2 : 4) {
                try show(positions.lowerBound + 40 + sample * 4)
                clock.run(milliseconds: 1_200)
                try take("zoom", "\(type) Fit to 100%, first", tail: 200, goals: [("sharp", isActual)], toActual)
                if sample == 0 { image("\(type)-actual") }
                try take("zoom", "\(type) 100% to Fit", tail: 200, goals: [("sharp", isFit)], toActual)
                try take("zoom", "\(type) Fit to 100%, again", tail: 200, goals: [("sharp", isActual)], toActual)
                if sample == 0 { try pan(type) }
                toActual()
                try wait("Fit", until: isFit)
            }
            try show(positions.lowerBound + 70)
            toActual()
            try wait("100%", until: isActual)
            // The neighbours get ready first, as they do while a photo is looked at.
            for _ in 0..<(quick ? 3 : 6) {
                clock.run(milliseconds: 1_500)
                try take("zoom", "\(type) next photo at 100%", goals: [("sharp", isActual)]) { self.pressNext() }
            }
            clock.run(milliseconds: 1_500)
            add("zoom", "\(type) at 100%, memory", "MB", FeelProcess.footprintMB)
            try take("zoom", "\(type) previous photo at 100%", goals: [("sharp", isActual)]) {
                self.key("\u{F702}", 123, [.numericPad, .function])
            }
            toActual()
            try wait("Fit", until: isFit)
            clock.run(milliseconds: 1_500)
            add("zoom", "\(type) back at Fit, memory", "MB", FeelProcess.footprintMB)
            for sample in 0..<(quick ? 4 : 6) {
                try show(positions.lowerBound + 4 + sample * 6)
                toActual()
                try wait("100%", until: isActual)
                try burst(type, from: positions.lowerBound + 4 + sample * 6, until: isActual)
                toActual()
                try wait("Fit", until: isFit)
            }
        }
    }

    /// Three presses faster than a recipe builds, from a photo whose neighbours are ready.
    private func burst(_ type: String, from position: Int, until isActual: @escaping () -> Bool) throws {
        let name = "\(type) three quick next at 100%"
        let isReady = { (offset: Int) in
            HighResolutionImagePipeline.shared.sourceIsCachedForTesting(for: self.store.items[self.store.visibleIndices[position + offset]])
        }
        try wait("the next two photos at 100%") { isReady(1) && isReady(2) }
        waitForQuietRecipes()
        settle()
        add("zoom", "\(name), third ready before", "of 1", isReady(3) ? 1 : 0)
        clock.forget()
        let cpu = FeelProcess.cpuSeconds
        var pressed = 0, third = 0.0, sharp: Double?
        clock.afterBusy = { end in
            if pressed == 3, sharp == nil, isActual() { sharp = end }
        }
        try signposted(name) {
            clock.tick(every: 120, until: { pressed == 3 }) { now in
                self.pressNext()
                pressed += 1
                third = now
            }
            try wait("the third photo at 100%") { sharp != nil }
        }
        clock.afterBusy = nil
        add("zoom", "\(name), third press → sharp", "ms", sharp! - third)
        add("zoom", "\(name), CPU until sharp", "s", FeelProcess.cpuSeconds - cpu)
        waitForQuietRecipes()
        add("zoom", "\(name), CPU until the next photos are ready", "s", FeelProcess.cpuSeconds - cpu)
        XCTAssertEqual(store.currentIndex, store.visibleIndices[position + 3])
    }

    /// No new 100% recipe for longer than a neighbour usually waits for its turn.
    private func waitForQuietRecipes() {
        var last = -1
        while last != HighResolutionImagePipeline.shared.recipeBuildsForTesting {
            last = HighResolutionImagePipeline.shared.recipeBuildsForTesting
            clock.run(milliseconds: 1_200)
        }
    }

    private func pan(_ type: String) throws {
        guard let content = window.contentView,
              let scroll = descendants(of: content).compactMap({ $0 as? ActualSizeScrollView }).first
        else { throw FeelError(description: "No 100% view") }
        settle()
        clock.forget()
        var edges: [Double] = [], moved = false
        let began = FeelClock.now, duration = quick ? 1_500.0 : 3_000, origin = scroll.contentView.bounds.origin
        clock.tick(every: Self.frameMS, until: { FeelClock.now - began >= duration }) { now in
            // Up and down across the photo, turning before its edges, at 1,500 pt/s. Moves the clip
            // view as native scrolling does: this view tracks a gesture in its own event loop, which
            // synthetic events would hang.
            let step = min(100, 1_500 * (now - (edges.last ?? now - Self.frameMS)) / 1000)
            let direction = Int((now - began + 250) / 500).isMultiple(of: 2) ? -1.0 : 1
            edges.append(now)
            let clip = scroll.contentView
            clip.scroll(to: clip.constrainBoundsRect(clip.bounds.offsetBy(dx: 0, dy: direction * step)).origin)
            scroll.reflectScrolledClipView(clip)
            moved = moved || scroll.contentView.bounds.origin != origin
        }
        XCTAssertTrue(moved, "The 100% view did not pan")
        recordFrames("zoom", "\(type) pan at 100%", edges)
        let stopped = FeelClock.now
        try wait("tiles after the pan") { self.store.currentPhotoRepresentation == .raw }
        add("zoom", "\(type) pan at 100%, stop → sharp", "ms", FeelClock.now - stopped)
    }

    // MARK: Mark

    private func marking() throws {
        guard paths.contains("mark") else { return }
        try use(.gallery)
        guard let photos = runs().first(where: { $0.positions.count >= 26 })?.positions else {
            throw FeelError(description: "No run of one type to mark")
        }
        let undo = { self.key("z", 6, .command) }
        // The trailing save starts half a second after a mark.
        let saving = quick ? 800.0 : 1_200
        for sample in 0..<(quick ? 1 : 3) {
            let position = photos.lowerBound + 1 + sample * 4
            let index = store.visibleIndices[position]
            let marks: [(String, () -> Bool, () -> Void)] = [
                ("Yes", { self.store.items[index].rating == .yes }, { self.key("f", 3) }),
                ("No", { self.store.items[index].rating == .no }, { self.key("d", 2) }),
                ("star", { self.store.items[index].primaryFile.starRating != nil }, { self.key("4", 21) }),
                ("color", { self.store.items[index].primaryFile.colorLabel != nil }, { self.store.setColorLabel(.green) })
            ]
            for (name, isApplied, mark) in marks {
                try showWithNextPrefetched(position)
                let advances = name == "Yes" || name == "No"
                try take("mark", name, tail: saving, goals: [(advances ? "next photo sharp" : "shown", {
                    isApplied() && self.isSharp && (self.store.currentIndex != index) == advances
                })], mark)
                try take("mark", "undo \(name)", tail: saving, goals: [("shown", { !isApplied() && self.isSharp })], undo)
            }
        }
        try use(.grid)
        let all = store.visibleIndices.count
        for _ in 0..<(quick ? 1 : 2) {
            try take("mark", "Select All", tail: 200, goals: [("shown", { self.store.selectedIndices.count == all })]) {
                self.key("a", 0, .command)
            }
            // ⌘-click takes one photo out of the large selection, then puts it back.
            let clicked = store.visibleIndices[1]
            for isSelected in [false, true, false, true, false, true] {
                try take("mark", "⌘-click with everything selected", tail: 200, goals: [("shown", {
                    self.store.selectedIndices.contains(clicked) == isSelected && self.isFilled(self.grid)
                })]) { self.store.toggleSelection(of: clicked) }
            }
            try take("mark", "Yes to all", tail: 1_500, goals: [("shown", {
                self.store.items.allSatisfy { $0.rating == .yes } && self.isFilled(self.grid)
            })]) { self.key("f", 3) }
            try take("mark", "undo Yes to all", tail: 1_500, goals: [("shown", {
                self.store.items.allSatisfy { $0.rating == .undecided } && self.isFilled(self.grid)
            })], undo)
        }
        store.clearSelection()
        try unmarkedOnly { mode in
            for _ in 0..<(self.quick ? 2 : 5) { try self.markUnmarked(mode, tail: saving) }
            if mode == .gallery { try self.markDuringPrefetch(tail: saving) }
        }
    }

    /// Gallery, then Grid, with only Unmarked photos listed, so a marked one leaves.
    private func unmarkedOnly(_ body: (ViewMode) throws -> Void) throws {
        let everything = store.items.count
        store.filter.excludedDecisionStates = [.yes, .no, .mixed]
        for mode in [ViewMode.gallery, .grid] {
            try use(mode)
            store.setIndex(store.visibleIndices[20])
            try body(mode)
        }
        store.filter = PhotoFilter()
        store.selectAllVisible()
        store.rate(.undecided)
        store.clearSelection()
        try wait("unmarked photos") { self.store.visibleIndices.count == everything }
        clock.run(milliseconds: 1_500)
    }

    private func markUnmarked(_ mode: ViewMode, tail: Double) throws {
        let position = store.visibleIndices.firstIndex(of: store.currentIndex)!
        let next = store.visibleIndices[position + 1], left = store.visibleIndices.count - 1
        let isApplied = { self.store.visibleIndices.count == left && self.store.currentIndex == next }
        if mode == .gallery {
            try showWithNextPrefetched(position)
            try take("mark", "Yes with Unmarked filter, Gallery", tail: tail, goals: [
                ("next photo sharp", { isApplied() && self.isSharp && self.hasPhotoPixels }),
                ("Browser filled", { isApplied() && self.isFilled(self.browser) })
            ]) { self.key("f", 3) }
        } else {
            try take("mark", "Yes with Unmarked filter, Grid", tail: tail, goals: [
                ("tiles settled", { isApplied() && self.isFilled(self.grid) })
            ]) { self.key("f", 3) }
        }
    }

    /// Fast culling: Yes while the next photo is still decoding. The mark's
    /// filter change must not throw that decode away.
    private func markDuringPrefetch(tail: Double) throws {
        for (type, positions) in runs() {
            guard positions.count >= 60 else { continue }
            // A JPEG XL tile decodes its whole photo, so loading tiles would
            // take half the speed from the decode timed here.
            let near = store.visibleIndices.dropFirst(positions.lowerBound).prefix(90).map { store.items[$0] }
            try drain("thumbnails") { await Self.load(near[...], from: .shared) }
            for sample in 0..<(quick ? 3 : 6) {
                let position = positions.lowerBound + 10 + sample * 8
                try show(position)
                let item = store.items[store.visibleIndices[position + 1]], next = store.visibleIndices[position + 1]
                try wait("the next photo's decode", timeout: 4_000) {
                    ImagePipeline.shared.decodeWaiterCountForTesting(for: item, full: true) > 0
                        && ImagePipeline.shared.prefetchLaneForTesting.held || self.isPrefetched(position + 1)
                }
                let decodes = ImagePipeline.shared.sourceDecodesForTesting.full
                let name = "\(type) Yes with Unmarked filter, next still decoding"
                try take("mark", name, settles: false, tail: tail, goals: [("next photo sharp", {
                    self.store.currentIndex == next && self.isSharp && self.hasPhotoPixels
                })]) { self.key("f", 3) }
                add("mark", "\(name), decodes after it", "", Double(ImagePipeline.shared.sourceDecodesForTesting.full - decodes))
            }
        }
    }

    private func culling() throws {
        guard paths.contains("cull") else { return }
        try unmarkedOnly(cull)
    }

    /// One Yes a second for longer than the five-second save deadline, so saves
    /// that run while marking are part of the measured time.
    private func cull(_ mode: ViewMode) throws {
        settle()
        clock.forget()
        let cpu = FeelProcess.cpuSeconds, marks = 12, started = Date()
        var edges: [Double] = [], pending: Double?, latencies: [Double] = []
        clock.afterBusy = { end in
            if let pressed = pending, mode == .gallery ? self.isSharp : self.isFilled(self.grid) {
                latencies.append(end - pressed)
                pending = nil
            }
        }
        let name = "one Yes a second, Unmarked filter, \(mode == .grid ? "Grid" : "Gallery")"
        signposted(name) {
            clock.tick(every: 1_000, until: { edges.count == marks }) { now in
                edges.append(now)
                pending = now
                self.key("f", 3)
            }
            clock.run(milliseconds: 1_000)
        }
        clock.afterBusy = nil
        guard latencies.count == marks else { throw FeelError(description: "\(name): \(latencies.count) of \(marks) marks settled within a second") }
        let saved = try FileManager.default.attributesOfItem(
            atPath: folder.appendingPathComponent(SessionConstants.sidecarName).path)[.modificationDate] as? Date
        XCTAssertGreaterThan(saved ?? .distantPast, started, "No save ran during the cull")
        latencies.forEach { add("cull", "\(name), mark → next settled", "ms", $0) }
        add("cull", "\(name), longest main block", "ms", clock.busy.map { $0.end - $0.start }.max() ?? 0)
        add("cull", "\(name), CPU", "s", FeelProcess.cpuSeconds - cpu)
    }

    // MARK: Filter and sort

    private func filtering() throws {
        guard paths.contains("filter") else { return }
        try use(.grid)
        store.setIndex(store.visibleIndices[0])
        // A third Yes, a third No, so decision filters and sorting have work to do.
        for (rating, offset) in [(Rating.yes, 0), (.no, 1)] {
            store.setSelection(Set(store.visibleIndices.enumerated().filter { $0.offset % 3 == offset }.map(\.element)))
            store.rate(rating)
        }
        store.clearSelection()
        store.setIndex(store.visibleIndices[0])
        try wait("the marked tiles") { self.isFilled(self.grid) }
        clock.run(milliseconds: 3_000)
        let types = Set(store.items.map(\.fileTypeLabel)).sorted()

        func change(_ name: String, count: Int? = nil, _ action: @escaping () -> Void) throws {
            let before = grid, generation = before?.projectionGeneration
            try take("filter", name, tail: 500, goals: [("tiles settled", {
                guard let grid = self.grid, count == nil || self.store.visibleIndices.count == count,
                      grid !== before || grid.projectionGeneration != generation else { return false }
                return self.isFilled(grid)
            })], action)
        }
        func matching(_ filter: (PhotoItem) -> Bool) -> Int { store.items.count(where: filter) }
        let everything = store.items.count
        for sample in 0..<(quick ? 1 : 3) {
            try change("Yes only", count: matching { $0.rating == .yes }) {
                self.store.filter.excludedDecisionStates = [.no, .undecided, .mixed]
            }
            if sample == 0 { image("yes-only") }
            try change("clear decision filter", count: everything) { self.store.filter = PhotoFilter() }
            try change("one file type", count: matching { $0.fileTypeLabel == types[0] }) {
                self.store.filter.excludedTypes = Set(types.dropFirst())
            }
            try change("clear type filter", count: everything) { self.store.filter = PhotoFilter() }
            // Search waits 50 ms for the next letter by design; the row includes it.
            try change("search keystroke") { self.store.filter.searchText = "1" }
            try change("second search keystroke") { self.store.filter.searchText = "12" }
            try change("clear search", count: everything) { self.store.filter = PhotoFilter() }
            try change("sort by name") { self.store.sort = PhotoSort(key: .name, ascending: true) }
            try change("sort by decision") { self.store.sort = PhotoSort(key: .decision, ascending: true) }
            try change("sort by date") { self.store.sort = PhotoSort(key: .captureDate, ascending: true) }
        }
        for interval in [90.0, 140] {
            for _ in 0..<(quick ? 2 : 4) { try typeSearch(every: interval) }
        }
    }

    /// Five letters in Filter's search field. A letter is late when the main
    /// thread was filtering as it arrived, so it shows after its own frame.
    private func typeSearch(every interval: Double) throws {
        let name = "typing every \(Int(interval)) ms", letters = ["x", "t", "0", "1", "2"]
        let expected = store.items.count { $0.searchableText.contains(letters.joined()) }
        let panel = FeelWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 340, height: 560),
                               styleMask: [.titled], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.contentView = NSHostingView(rootView: FilterView(store: store).tint(Color.louppeAccent))
        panel.orderBack(nil)
        defer {
            panel.contentView = nil
            panel.close()
            store.filter = PhotoFilter()
        }
        settle()
        guard let field = descendants(of: panel.contentView!).compactMap({ $0 as? NativeSearchField.SearchField }).first,
              panel.makeFirstResponder(field), let editor = field.currentEditor() as? NSTextView
        else { throw FeelError(description: "No search field to type in") }
        settle()
        clock.forget()
        let cpu = FeelProcess.cpuSeconds, projections = grid?.projectionGeneration ?? 0
        let start = FeelClock.now + 50
        var typed = 0, shown: [Double] = []
        clock.afterBusy = { end in
            while shown.count < typed { shown.append(end - start - Double(shown.count) * interval) }
        }
        signposted(name) {
            clock.tick(every: 1, until: { typed == letters.count }) { now in
                guard now >= start + Double(typed) * interval else { return }
                editor.insertText(letters[typed], replacementRange: NSRange(location: NSNotFound, length: 0))
                typed += 1
            }
            clock.run(until: {
                self.store.visibleIndices.count == expected && self.isFilled(self.grid)
            }, timeout: 10_000)
        }
        let settled = FeelClock.now - start - Double(letters.count - 1) * interval
        clock.afterBusy = nil
        guard field.stringValue == letters.joined(), store.visibleIndices.count == expected
        else { throw FeelError(description: "\(name): \(field.stringValue) left \(store.visibleIndices.count) photos") }
        add("filter", "\(name), letter shown, median", "ms", Self.percentile(shown, 0.5))
        add("filter", "\(name), letter shown, latest", "ms", shown.max() ?? 0)
        add("filter", "\(name), last letter → tiles settled", "ms", settled)
        add("filter", "\(name), lists shown", "", Double((grid?.projectionGeneration ?? 0) - projections))
        add("filter", "\(name), longest main block", "ms", clock.busy.map { $0.end - $0.start }.max() ?? 0)
        add("filter", "\(name), work", "ms", clock.busy.map { $0.end - $0.start }.reduce(0, +))
        add("filter", "\(name), CPU", "s", FeelProcess.cpuSeconds - cpu)
    }

    // MARK: View switch

    private func switchingViews() throws {
        guard paths.contains("view") else { return }
        try use(.gallery)
        try wait("Gallery") { self.isSharp }
        for _ in 0..<(quick ? 3 : 6) {
            try take("view", "Gallery to Grid", tail: 300, goals: [("tiles filled", { self.isFilled(self.grid) })]) {
                self.key("g", 5)
            }
            try take("view", "Grid to Gallery", tail: 300, goals: [
                ("photo sharp", { self.store.viewMode == .gallery && self.isSharp && self.hasPhotoPixels }),
                ("Browser filled", { self.isFilled(self.browser) })
            ]) { self.key("g", 5) }
        }
    }
}
