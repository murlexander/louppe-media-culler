import Foundation
import XCTest
@testable import Louppe

/// Read-only opt-in profile of a first opening: an empty metadata cache, so
/// every header is read. `LouppeSpeedOpeningTests` measures warm openings.
@MainActor
final class LouppeSpeedColdOpeningTests: XCTestCase {
    func testFirstOpeningOfProvidedFolders() async throws {
        try SpeedBenchmark.requireEnabled()
        guard let paths = ProcessInfo.processInfo.environment["LOUPPE_OPENING_FOLDERS"] else {
            throw XCTSkip("Set LOUPPE_OPENING_FOLDERS to colon-separated disposable fixture folders")
        }
        let report = SpeedReport(suite: "cold-opening")
        for path in paths.split(separator: ":") {
            let root = URL(fileURLWithPath: String(path), isDirectory: true)
            let scratch = FileManager.default.temporaryDirectory
                .appendingPathComponent("Louppe-Cold-Opening-\(UUID())", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: scratch) }
            let persistence = SessionPersistence(backupDirectory: scratch.appendingPathComponent("backup"))
            var samples: [Double] = []
            var count = 0
            for iteration in 0...SpeedBenchmark.repetitions {
                let cache = scratch.appendingPathComponent("cache-\(iteration)", isDirectory: true)
                let metrics = try await Task.detached(priority: .userInitiated) {
                    let index = ArchiveMetadataIndex(folder: root, cacheDirectory: cache)
                    let recorder = SessionOpeningRecorder()
                    _ = try await SessionOpeningWorker.prepare(folder: root, pairingMode: .together,
                        persistence: persistence, recorder: recorder, hooks: .init(metadataIndex: index))
                    return recorder.snapshot()
                }.value
                XCTAssertEqual(metrics.metadataIndexHits, 0)
                count = metrics.physicalFileCount
                if iteration > 0 { samples.append(metrics.elapsed * 1000) }
            }
            try report.recordSamples(name: "cold-opening.\(root.lastPathComponent)", count: count, samplesMS: samples)
        }
        try report.finish()
    }
}
