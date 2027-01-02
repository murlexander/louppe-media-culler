import Foundation

/// Coalesces per-file progress so fast operations don't flood the main actor.
struct ThrottledProgress {
    let total: Int
    let callback: CleanUpWorker.Progress
    private(set) var done = 0
    private var lastReportedDone = 0
    private var lastReport = Date.distantPast

    init(total: Int, callback: @escaping CleanUpWorker.Progress) {
        self.total = total
        self.callback = callback
    }

    mutating func advance(by amount: Int = 1) {
        done = min(done + amount, total)
        let now = Date()
        if done == total || done - lastReportedDone >= 50 || now.timeIntervalSince(lastReport) >= 0.1 {
            callback(done, total)
            lastReportedDone = done
            lastReport = now
        }
    }

    mutating func finish() {
        done = total
        if done != lastReportedDone { callback(done, total) }
    }
}

/// Reports bytes at most ten times a second. A rollback reports at once, so the
/// visible amount never claims a copy that was removed.
/// In-flight bytes of the file being copied are shown separately and are
/// retracted at once if that file does not reach its destination.
final class ThrottledByteProgress {
    let total: Int64
    let callback: ExportWorker.ByteProgress
    private(set) var completed: Int64 = 0
    private var inFlight: Int64 = 0
    private var lastReport = Date.distantPast
    private var lastReported: Int64 = -1

    init(total: Int64, callback: @escaping ExportWorker.ByteProgress) {
        self.total = max(0, total)
        self.callback = callback
    }

    private var visible: Int64 {
        min(completed.addingUpToMaximum(inFlight), total)
    }

    func advance(by amount: Int64) {
        let amount = max(0, amount)
        inFlight = 0
        completed = min(completed.addingUpToMaximum(amount), total)
        reportIfNeeded(force: completed == total)
    }

    /// Bytes written so far for the current file, capped at its planned size.
    func setInFlight(_ amount: Int64, limit: Int64) {
        inFlight = min(max(0, amount), max(0, limit))
        reportIfNeeded(force: false)
    }

    func clearInFlight() {
        guard inFlight != 0 else { return }
        inFlight = 0
        reportIfNeeded(force: true)
    }

    func retract(by amount: Int64) {
        inFlight = 0
        completed = max(0, completed - max(0, amount))
        reportIfNeeded(force: true)
    }

    func finish() {
        inFlight = 0
        guard completed != total else { return }
        completed = total
        reportIfNeeded(force: true)
    }

    private func reportIfNeeded(force: Bool) {
        guard total > 0 else { return }
        let value = visible
        // In-flight and completion updates can name the same amount; repeat
        // nothing the photographer has already seen.
        guard value != lastReported else { return }
        let now = Date()
        guard force || now.timeIntervalSince(lastReport) >= 0.1 else { return }
        callback(value, total)
        lastReport = now
        lastReported = value
    }
}

/// Carries one worker's within-file copy progress and Stop check into the
/// synchronous descriptor copy. Only the worker thread touches `onBytes`.
final class InFileCopyMonitor: @unchecked Sendable {
    let isCancelled: @Sendable () -> Bool
    var onBytes: ((Int64) -> Void)?

    init(isCancelled: @escaping @Sendable () -> Bool) {
        self.isCancelled = isCancelled
    }

    func report(_ copied: Int64) -> Bool {
        onBytes?(copied)
        return !isCancelled()
    }
}
