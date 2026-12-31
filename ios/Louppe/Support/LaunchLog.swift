import SwiftUI

/// How long Home takes to open, one line for each opening, in Documents/launch-log.txt. Only builds made with
/// LAUNCH_LOG have any of it. In all others these calls are empty and nothing is left of them.
///
/// The line holds times, counts and the kind of device and opening. No names, places, titles or identifiers.
enum LaunchLog {
    enum Mark: Int, CaseIterable, Sendable {
        /// The first line of the app, and its model made.
        case app, model
        /// Home was asked for its content for the first time.
        case body
        /// These four are noted when they are on the screen, not when they are set.
        case remembered, trips, albums, types
        /// Every photo has been read.
        case whole
    }

    #if !LAUNCH_LOG
    @inline(__always) static func mark(_ mark: Mark) {}
    @inline(__always) static func counts(photos: @autoclosure () -> Int, albums: @autoclosure () -> Int) {}
    #endif
}

extension View {
    /// For the covers on Home: says when each one that can be seen has its picture.
    @inline(__always) func launchCover(isThere: Bool) -> some View {
        #if LAUNCH_LOG
        modifier(LaunchLog.CoverWatch(isThere: isThere))
        #else
        self
        #endif
    }
}

#if LAUNCH_LOG
import os

extension LaunchLog {
    /// The first call of each kind counts. It takes a clock and a lock, about a microsecond, on any thread.
    static func mark(_ mark: Mark) {
        let now = Clock.now
        let isNew = state.withLock { state in
            guard state.isOpen, state.called[mark] == nil else { return false }
            state.called[mark] = now
            // UIKit takes this away as it starts, so it has to be read before.
            if mark == .app { state.isPrewarmed = getenv("ActivePrewarm") != nil }
            return true
        }
        guard isNew else { return }
        // Nothing but the clock in these three. The first two come before iOS has started the app.
        if mark == .app || mark == .model || mark == .whole { return note(Clock.now - now, mark) }
        // At once on the main thread, or the first frames would be missed.
        if Thread.isMainThread { MainActor.assumeIsolated { Recorder.shared.take(mark) } } else { Task { @MainActor in Recorder.shared.take(mark) } }
        note(Clock.now - now, mark)
    }

    private static func note(_ cost: Double, _ mark: Mark) { state.withLock { $0.cost.append((mark, cost)) } }

    static func counts(photos: @autoclosure () -> Int, albums: @autoclosure () -> Int) {
        let photos = photos(), albums = albums()
        state.withLock { ($0.photos, $0.albums) = (max($0.photos, photos), max($0.albums, albums)) }
    }

    fileprivate struct State {
        var isOpen = true
        /// When each was called, by the clock that never jumps.
        var called: [Mark: Double] = [:]
        var photos = 0, albums = 0, isPrewarmed = false
        /// What each mark took, in milliseconds.
        var cost: [(mark: Mark, time: Double)] = []
    }
    fileprivate static let state = OSAllocatedUnfairLock(initialState: State())

    fileprivate enum Clock {
        static var now: Double { Double(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1e6 }

        /// When iOS made the process, on the same clock. After a prewarming that is long before the tap.
        static func processStart() -> Double {
            var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride, name = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
            sysctl(&name, 4, &info, &size, nil, 0)
            let began = Double(info.kp_proc.p_starttime.tv_sec) * 1e3 + Double(info.kp_proc.p_starttime.tv_usec) / 1e3
            return now - (Date().timeIntervalSince1970 * 1e3 - began)
        }

        /// Milliseconds of processor time that the whole app has used so far, and its memory in MB.
        static var used: (cpu: Double, memory: Int) {
            var usage = rusage()
            getrusage(RUSAGE_SELF, &usage)
            func ms(_ time: timeval) -> Double { Double(time.tv_sec) * 1e3 + Double(time.tv_usec) / 1e3 }
            var info = task_vm_info_data_t(), count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
            _ = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) } }
            return (ms(usage.ru_utime) + ms(usage.ru_stime), Int(info.phys_footprint >> 20))
        }
    }

    /// Follows the frames of the screen while the app opens.
    @MainActor fileprivate final class Recorder: NSObject {
        static let shared = Recorder()

        private var link: CADisplayLink?
        /// What waits for its frame, and how many frames have begun since.
        private var waiting: [(name: String, ticks: Int)] = []
        private var shown: [String: Double] = [:]
        private var hidden: Set<UUID> = [], seen = 0
        /// When the last missing one got its picture.
        private var covers: Double?
        private var last: Double?, gap = 0.0
        private var cpuAtFrame: Double?
        private var isWritten = false, isAsked = false
        /// Leaving and coming back.
        private var left: Double?, back: (at: Double, cpu: Double, active: Double?, frame: Double?, ticks: Int)?

        func take(_ mark: Mark) {
            switch mark {
            case .app, .model, .whole: break
            case .body, .remembered, .trips, .albums, .types:
                guard !isWritten else { return }
                waiting.append((mark == .body ? "frame" : "\(mark)", 0))
                // Making the first link and asking for the first notification each take milliseconds, so they wait until this turn is over.
                if link == nil { DispatchQueue.main.async { if mark == .body { self.listen() }; self.run() } }
                // An opening without access to photos, or one that fails, has no end of its own. Counted from here,
                // since iOS may hold a process that it started ahead of time for hours before Home is asked for.
                if mark == .body {
                    isAsked = true
                    Task { try? await Task.sleep(for: .seconds(20)); finish() }
                }
            }
        }

        private func listen() {
            if UIApplication.shared.applicationState == .active { becameActive() }
            let center = NotificationCenter.default
            center.addObserver(self, selector: #selector(becameActive), name: UIApplication.didBecomeActiveNotification, object: nil)
            center.addObserver(self, selector: #selector(leaves), name: UIApplication.didEnterBackgroundNotification, object: nil)
            center.addObserver(self, selector: #selector(comes), name: UIApplication.willEnterForegroundNotification, object: nil)
        }

        private func run() {
            guard link == nil else { return }
            let link = CADisplayLink(target: self, selector: #selector(tick))
            link.add(to: .main, forMode: .common)
            self.link = link
        }

        /// What was set before a frame began is handed to the screen at the end of that turn of the main thread. The
        /// second tick after it is therefore the first moment at which it can be seen, give or take one frame.
        @objc private func tick(_ link: CADisplayLink) {
            let now = Clock.now
            if let last, shown["frame"] != nil { gap = max(gap, now - last) }
            last = now
            // What was set before Home was asked for its content is not on the screen before Home is.
            guard isAsked else { return }
            for index in waiting.indices { waiting[index].ticks += 1 }
            for one in waiting where one.ticks >= 2 {
                // Of the covers the last time counts, of all others the first.
                if one.name == "covers" || shown[one.name] == nil { shown[one.name] = now }
                if one.name == "frame" { cpuAtFrame = Clock.used.cpu }
            }
            waiting.removeAll { $0.ticks >= 2 }
            if var now = back, now.frame == nil {
                now.ticks += 1
                if now.ticks == 2 { now.frame = Clock.now }
                back = now
            }
            checkEnd()
        }

        func cover(_ id: UUID, isMissing: Bool, isNew: Bool) {
            // Later ones come from scrolling and from other screens.
            guard !isWritten, !areCoversDone else { return }
            if isNew { seen += 1 }
            let had = !hidden.isEmpty
            if isMissing { hidden.insert(id) } else { hidden.remove(id) }
            guard hidden.isEmpty, had || isNew else { return }
            covers = Clock.now
            waiting += [("coversfirst", 0), ("covers", 0)]
        }
        func gone(_ id: UUID) { hidden.remove(id) }

        /// The true trips and albums stand, and so do their pictures.
        private var areCoversDone = false
        private var end: Double?
        private func checkEnd() {
            let now = Clock.now
            if !areCoversDone, shown["trips"] != nil, shown["albums"] != nil, hidden.isEmpty, covers.map({ now - $0 > 300 }) ?? false { areCoversDone = true }
            guard !isWritten else { if back == nil || back?.frame != nil { stop() }; return }
            guard areCoversDone, shown["types"] != nil, state.withLock({ $0.called[.whole] != nil }) else { return }
            // A moment more for what the opening still costs.
            if let end { if now - end > 1500 { finish() } } else { end = now }
        }

        private func stop() { link?.invalidate(); link = nil; last = nil }

        private func finish() {
            guard !isWritten else { return }
            isWritten = true
            stop()
            let used = Clock.used, state = LaunchLog.state.withLock { state in state.isOpen = false; return state }
            let start = Clock.processStart()
            func ms(_ time: Double?) -> String { time.map { String(Int(($0 - start).rounded())) } ?? "-" }
            var line = "app=\(ms(state.called[.app])) model=\(ms(state.called[.model])) body=\(ms(state.called[.body])) frame=\(ms(shown["frame"]))"
            for one in ["remembered", "trips", "albums", "types"] { line += " \(one)=\(ms(shown[one]))" }
            line += " coversfirst=\(ms(shown["coversfirst"])) covers=\(ms(shown["covers"])) whole=\(ms(state.called[.whole])) active=\(ms(shown["active"]))"
            line += " seen=\(seen) missing=\(hidden.count) gap=\(Int(gap)) cpuframe=\(cpuAtFrame.map { String(Int($0)) } ?? "-") cpu=\(Int(used.cpu)) mb=\(used.memory) cost=\(state.cost.map { "\($0.mark):" + String(format: "%.2f", $0.time) }.joined(separator: ","))"
            line += " photos=\(state.photos) listed=\(state.albums) prewarmed=\(state.isPrewarmed ? 1 : 0)"
            #if targetEnvironment(simulator)
            // To lay a film of the screen beside it.
            line += " at=\(Int(Date().timeIntervalSince1970 * 1e3 - (Clock.now - start)))"
            #endif
            LaunchLog.queue.async { [line] in LaunchLog.write("kind=\(LaunchLog.kind()) \(line)") }
        }

        @objc private func becameActive() {
            if shown["active"] == nil { shown["active"] = Clock.now }
            if back?.active == nil { back?.active = Clock.now }
        }

        @objc private func leaves() {
            finish()
            left = Clock.now
            // iOS may stop the app any moment now.
            LaunchLog.queue.sync {}
        }

        @objc private func comes() {
            guard let left else { return }
            let now = Clock.now, away = now - left
            self.left = nil
            back = (now, Clock.used.cpu, nil, nil, 0)
            run()
            Task {
                try? await Task.sleep(for: .seconds(3))
                guard let was = back, was.at == now else { return }
                back = nil
                stop()
                let used = Clock.used
                func ms(_ time: Double?) -> String { time.map { String(Int(($0 - was.at).rounded())) } ?? "-" }
                let line = "kind=back frame=\(ms(was.frame)) active=\(ms(was.active)) cpu=\(Int(used.cpu - was.cpu)) mb=\(used.memory) away=\(Int(away / 1000))"
                LaunchLog.queue.async { LaunchLog.write(line) }
            }
        }
    }

    struct CoverWatch: ViewModifier {
        let isThere: Bool
        @State private var id = UUID()
        @State private var isSeen = false

        func body(content: Content) -> some View {
            content
                .onGeometryChange(for: Bool.self) { $0.bounds(of: .scrollView)?.intersects(CGRect(origin: .zero, size: $0.size)) ?? true } action: { isVisible in
                    let isNew = isVisible && !isSeen
                    if isVisible { isSeen = true }
                    Recorder.shared.cover(id, isMissing: isVisible && !isThere, isNew: isNew)
                }
                .onChange(of: isThere) { if isSeen { Recorder.shared.cover(id, isMissing: !isThere, isNew: false) } }
                .onDisappear { Recorder.shared.gone(id) }
        }
    }

    // MARK: The file

    private static let queue = DispatchQueue(label: "launch log", qos: .utility)
    private static let limit = 128 << 10

    /// Told apart by what the last opening left: where the app lies, which is new after each install, and which
    /// start of the device it was. This little note stays out of the log.
    private static func kind() -> String {
        var boot = [CChar](repeating: 0, count: 64), size = boot.count
        if sysctlbyname("kern.bootsessionuuid", &boot, &size, nil, 0) != 0 || boot[0] == 0 {
            var time = timeval(), size = MemoryLayout<timeval>.stride
            sysctlbyname("kern.boottime", &time, &size, nil, 0)
            // It moves by a little when the clock is set.
            boot = Array("\(time.tv_sec / 600)".utf8CString)
        }
        let new = [Bundle.main.bundlePath, String(decoding: boot.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)]
        let url = URL.applicationSupportDirectory.appending(path: "launch-log-last.json")
        let old = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([String].self, from: $0) }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(new).write(to: url, options: .atomic)
        guard let old, old.count == 2 else { return "installed" }
        return old[0] != new[0] ? "updated" : old[1] != new[1] ? "restarted" : "cold"
    }

    private static func write(_ text: String) {
        var system = utsname()
        uname(&system)
        let model = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"].map { "sim-" + $0 }
            ?? withUnsafeBytes(of: &system.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "-", info = ProcessInfo.processInfo
        let line = Data("\(Date.now.formatted(.iso8601)) build=\(build) device=\(model) ios=\(info.operatingSystemVersion.majorVersion).\(info.operatingSystemVersion.minorVersion) \(text) heat=\(info.thermalState.rawValue) saver=\(info.isLowPowerModeEnabled ? 1 : 0)\n".utf8)
        let url = URL.documentsDirectory.appending(path: "launch-log.txt")
        var all = (try? Data(contentsOf: url)) ?? Data()
        if all.count > limit { all = all.suffix(limit / 2); all = all[(all.firstIndex(of: 10).map { $0 + 1 } ?? all.startIndex)...] }
        try? (all + line).write(to: url, options: .atomic)
    }
}
#endif
