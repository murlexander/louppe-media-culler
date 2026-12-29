// Launch time of a throwaway Louppe bundle: process start → window on screen,
// and → a folder's session published. Run through `Tests/run_feel_tests.sh launch`.
//   measure_launch <app> <launches> <results.json> <label=folder>...
// The app starts in the background with a private home folder, and is asked to
// quit normally. The window server says when a window is on screen, not when it
// takes input, and nothing here restarts the Mac or clears its file cache.
import AppKit
import Foundation

let arguments = CommandLine.arguments
let app = URL(fileURLWithPath: arguments[1]), launches = Int(arguments[2])!
let executable = app.appendingPathComponent("Contents/MacOS/Louppe")

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}
guard !NSWorkspace.shared.runningApplications.contains(where: { $0.executableURL?.lastPathComponent == "Louppe" }) else {
    fail("A Louppe is already running; launch times are not measured beside it.")
}

func hasWindow(_ pid: pid_t) -> Bool {
    let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    return windows.contains {
        $0[kCGWindowOwnerPID as String] as? pid_t == pid && $0[kCGWindowLayer as String] as? Int == 0
            && ($0[kCGWindowAlpha as String] as? Double ?? 0) > 0
    }
}

/// The app's own "Opening ready" line, with the unified log's timestamp.
func readyDate(_ pid: pid_t, since start: Date) -> Date? {
    let log = Process(), pipe = Pipe()
    log.executableURL = URL(fileURLWithPath: "/usr/bin/log")
    log.arguments = ["show", "--last", "1m", "--style", "ndjson", "--predicate",
                     "processID == \(pid) AND category == \"OpeningReadiness\" AND eventMessage BEGINSWITH \"Opening ready\""]
    log.standardOutput = pipe
    log.standardError = FileHandle.nullDevice
    try! log.run()
    let output = pipe.fileHandleForReading.readDataToEndOfFile()
    log.waitUntilExit()
    let format = DateFormatter()
    format.locale = Locale(identifier: "en_US_POSIX")
    format.dateFormat = "yyyy-MM-dd HH:mm:ss.SSSSSSZ"
    for line in output.split(separator: 10) {
        guard let entry = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let stamp = entry["timestamp"] as? String, let date = format.date(from: stamp), date > start else { continue }
        return date
    }
    return nil
}

func launch(_ folder: String?, home: URL) -> (window: Double, ready: Double?) {
    let process = Process()
    process.executableURL = executable
    process.arguments = folder.map { ["-openFolder", $0] } ?? []
    process.environment = ProcessInfo.processInfo.environment.merging(
        ["LOUPPE_BACKGROUND_LAUNCH": "1", "CFFIXED_USER_HOME": home.path]) { $1 }
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    let start = Date()
    try! process.run()
    let pid = process.processIdentifier
    while !hasWindow(pid) {
        guard process.isRunning, Date().timeIntervalSince(start) < 30 else { fail("Louppe showed no window") }
        usleep(2_000)
    }
    let window = Date().timeIntervalSince(start) * 1000
    var ready: Double?
    if folder != nil {
        while ready == nil, Date().timeIntervalSince(start) < 60 {
            usleep(1_500_000)
            ready = readyDate(pid, since: start).map { $0.timeIntervalSince(start) * 1000 }
        }
        if ready == nil { print("No readiness line for \(folder!)") }
    } else {
        usleep(1_000_000)
    }
    // Our own process only, and a normal quit: it saves its session first.
    NSRunningApplication(processIdentifier: pid)?.terminate()
    let deadline = Date().addingTimeInterval(20)
    while process.isRunning, Date() < deadline { usleep(50_000) }
    if process.isRunning { fail("Louppe \(pid) has not quit; left running") }
    return (window, ready)
}

var rows: [[String: Any]] = []
func add(_ name: String, _ samples: [Double]) {
    let sorted = samples.sorted()
    guard !sorted.isEmpty else { return }
    let value = (sorted[(sorted.count - 1) / 2] + sorted[sorted.count / 2]) / 2
    rows.append(["path": "launch", "name": name, "unit": "ms", "value": value, "samples": samples])
}

let home = app.deletingLastPathComponent().appendingPathComponent("home")
try FileManager.default.createDirectory(at: home.appendingPathComponent("Library/Preferences"), withIntermediateDirectories: true)
// Discarded: the first launch of a new bundle is checked by the system and builds its caches.
_ = launch(nil, home: home)
add("start → Welcome window", (0..<launches).map { _ in launch(nil, home: home).window })
for argument in arguments.dropFirst(4) {
    let parts = argument.split(separator: "=", maxSplits: 1).map(String.init)
    _ = launch(parts[1], home: home)
    let results = (0..<launches).map { _ in launch(parts[1], home: home) }
    add("start → window, opening \(parts[0])", results.map(\.window))
    add("start → \(parts[0]) Ready, caches warm", results.compactMap(\.ready))
}
try JSONSerialization.data(withJSONObject: ["schemaVersion": 1, "rows": rows], options: [.prettyPrinted, .sortedKeys])
    .write(to: URL(fileURLWithPath: arguments[3]))
