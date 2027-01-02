import Foundation
import OSLog

/// Stages are separate from app phase: no incomplete scan is a Ready session.
enum SessionOpeningStage: String, CaseIterable, Sendable {
    case folderIdentity
    case discovery
    case pairing
    case metadata
    case metadataIdentityValidation
    case chronologicalSort
    case persistenceRead
    case decisionRestoration
    case nestedSessionMerge
    case previewIdentityValidation
    case previewPublication
    case finalIdentityValidation
    case derivedPreparation
    case mainPublication
    /// Main actor, inside `mainPublication`: the opening view's interaction
    /// handed to Ready by exact physical identity.
    case readyHandoff
    /// Main actor, after `mainPublication`: the rest of that turn, in which
    /// SwiftUI replaces the opening view with Ready's and lays it out.
    case readyViewSwap
}

struct SessionOpeningProgress: Equatable, Sendable {
    let stage: SessionOpeningStage
    let completed: Int
    let total: Int?

    /// "n / N" over the whole archive. Only the metadata stage counts towards
    /// a known total; the other stages report none, or a finished one.
    var archiveCount: String? {
        guard stage == .metadata, let total else { return nil }
        return "\(L10n.number(completed)) / \(L10n.number(total))"
    }
}

struct SessionOpeningMetrics: Sendable {
    let secondsByStage: [SessionOpeningStage: TimeInterval]
    let physicalFileCount: Int
    let itemCount: Int
    let elapsed: TimeInterval
    let metadataSnapshotReason: ArchiveMetadataIndex.MissReason
    let metadataIndexHits: Int
    let metadataMissReasons: [ArchiveMetadataIndex.MissReason: Int]
}

/// One scan owns this recorder. Small locked writes let GCD workers report
/// completion without allocating a task or retaining a publication per file.
final class SessionOpeningRecorder: @unchecked Sendable {
    private static let logger = Logger(subsystem: "com.alexandermarkin.louppe", category: "OpeningReadiness")
    private static let signposter = OSSignposter(
        subsystem: "com.alexandermarkin.louppe", category: "Folder Opening"
    )
    private let lock = NSLock()
    private let started = ProcessInfo.processInfo.systemUptime
    private var durations: [SessionOpeningStage: TimeInterval] = [:]
    private var latestProgress: SessionOpeningProgress?
    private var physicalCount = 0
    private var projectedCount = 0
    private var snapshotReason: ArchiveMetadataIndex.MissReason = .none
    private var indexHits = 0
    private var missReasons: [ArchiveMetadataIndex.MissReason: Int] = [:]

    func recordMetadataSnapshot(_ reason: ArchiveMetadataIndex.MissReason) {
        lock.withLock { snapshotReason = reason }
        Self.signposter.emitEvent("Metadata Snapshot", "\(reason.rawValue, privacy: .public)")
    }

    func recordMetadataLookup(_ reason: ArchiveMetadataIndex.MissReason) {
        lock.withLock {
            if reason == .hit { indexHits += 1 }
            else { missReasons[reason, default: 0] += 1 }
        }
    }

    func recordMetadataHits(_ count: Int) {
        lock.withLock { indexHits += count }
    }

    func measure<T>(_ stage: SessionOpeningStage, _ operation: () throws -> T) rethrows -> T {
        let start = ProcessInfo.processInfo.systemUptime
        let interval = Self.signposter.beginInterval("Opening Stage", "\(stage.rawValue, privacy: .public)")
        defer {
            Self.signposter.endInterval("Opening Stage", interval)
            record(stage, seconds: ProcessInfo.processInfo.systemUptime - start)
        }
        return try operation()
    }

    /// Measures from now until the main queue's next turn, so SwiftUI's update
    /// and layout pass after this turn's publication fall inside the interval.
    @MainActor
    func measureUntilNextMainTurn(_ stage: SessionOpeningStage, then completion: @escaping @MainActor () -> Void) {
        let start = ProcessInfo.processInfo.systemUptime
        let interval = Self.signposter.beginInterval("Opening Stage", "\(stage.rawValue, privacy: .public)")
        DispatchQueue.main.async {
            Self.signposter.endInterval("Opening Stage", interval)
            self.record(stage, seconds: ProcessInfo.processInfo.systemUptime - start)
            completion()
        }
    }

    func record(_ stage: SessionOpeningStage, seconds: TimeInterval) {
        lock.lock()
        durations[stage, default: 0] += seconds
        lock.unlock()
    }

    func progress(_ stage: SessionOpeningStage, completed: Int, total: Int? = nil) {
        lock.lock()
        latestProgress = SessionOpeningProgress(stage: stage, completed: completed, total: total)
        lock.unlock()
    }

    func takeProgress() -> SessionOpeningProgress? {
        lock.lock()
        defer { lock.unlock() }
        let progress = latestProgress
        latestProgress = nil
        return progress
    }

    func setCounts(physical: Int, items: Int) {
        lock.lock()
        physicalCount = physical
        projectedCount = items
        lock.unlock()
    }

    func snapshot() -> SessionOpeningMetrics {
        lock.lock()
        defer { lock.unlock() }
        return SessionOpeningMetrics(
            secondsByStage: durations, physicalFileCount: physicalCount,
            itemCount: projectedCount,
            elapsed: ProcessInfo.processInfo.systemUptime - started,
            metadataSnapshotReason: snapshotReason, metadataIndexHits: indexHits, metadataMissReasons: missReasons
        )
    }

    /// Aggregate local diagnostics contain no paths, filenames or asset IDs.
    /// Ready describes model authority; it does not claim displayed pixels.
    func logReadiness() {
        let metrics = snapshot()
        let publicationMS = (metrics.secondsByStage[.mainPublication] ?? 0) * 1000
        Self.logger.notice("Opening ready: items=\(metrics.itemCount, privacy: .public) physicalFiles=\(metrics.physicalFileCount, privacy: .public) workerAndPublicationMs=\(metrics.elapsed * 1000, privacy: .public) mainPublicationMs=\(publicationMS, privacy: .public) metadataSnapshot=\(metrics.metadataSnapshotReason.rawValue, privacy: .public) metadataHits=\(metrics.metadataIndexHits, privacy: .public) metadataMissReasons=\(String(describing: metrics.metadataMissReasons), privacy: .public)")
    }
}
