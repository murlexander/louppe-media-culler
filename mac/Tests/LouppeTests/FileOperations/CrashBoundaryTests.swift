import XCTest
@testable import Louppe

/// Kills a real process before each file and folder flush of Copy, Organize and
/// Move (and during Copy's data write), then recovers here and checks the
/// originals, other people's files, leftovers and a retry. SIGKILL keeps the
/// page cache, so this says nothing about power loss.
///
///     LOUPPE_CRASH_CHECK=1 Scripts/test.sh --filter CrashBoundaryTests
///
/// `LOUPPE_CRASH_CHECK_PARENT=/Volumes/Louppe…` puts the files on a disposable
/// image instead: APFS for all three, or ExFAT with `--filter
/// CrashBoundaryTests/testOrganize`. Journals stay in /private/tmp.
final class CrashBoundaryTests: XCTestCase {
    func testCopy() throws { try killAtEveryStep(of: .copy) }
    func testOrganize() throws { try killAtEveryStep(of: .organize) }
    func testMove() throws { try killAtEveryStep(of: .move) }

    /// The process that dies. It reports success only when it ran to the end.
    func testKilledProcess() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let operation = environment["LOUPPE_CRASH_OPERATION"].flatMap(FileWork.init),
              let root = environment["LOUPPE_CRASH_ROOT"], let step = environment["LOUPPE_CRASH_STEP"] else {
            throw XCTSkip("Started by the other tests in this class")
        }
        try Fixture(operation: operation, root: URL(fileURLWithPath: root, isDirectory: true)).run(dyingAt: step)
    }

    private func killAtEveryStep(of operation: FileWork) throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["LOUPPE_CRASH_CHECK"] == "1" else {
            throw XCTSkip("Set LOUPPE_CRASH_CHECK=1; required before each release")
        }
        let parent = environment["LOUPPE_CRASH_CHECK_PARENT"] ?? "/private/tmp"
        guard ["/private/tmp", "/Volumes/Louppe"].contains(where: parent.hasPrefix), !parent.contains("..") else {
            return XCTFail("refusing a folder that isn't disposable: \(parent)")
        }
        if operation == .copy {
            XCTAssertNotNil(try killAndRecover(operation, at: "data", in: parent), "Copy was not killed during its data write")
        }
        var step = 1
        var journals: [String] = []
        while let journal = try killAndRecover(operation, at: String(step), in: parent) {
            if journals.last != journal { journals.append(journal) }
            step += 1
            guard step <= 200 else { return XCTFail("\(operation) never finished") }
        }
        // Recovery depends on these checkpoints, so a kill must have met each, in this order.
        var missing = operation.journals[...]
        for journal in journals where journal == missing.first { missing.removeFirst() }
        XCTAssertEqual(missing, [], "\(operation) was only killed with its journal at \(journals)")
        print("CRASH_BOUNDARY_RESULT operation=\(operation) killed=\(step - 1) journals=\(journals) parent=\(parent)")
    }

    /// Returns what the journal said at the kill, or nil when the operation
    /// finished before reaching `step`.
    private func killAndRecover(_ operation: FileWork, at step: String, in parent: String) throws -> String? {
        let root = URL(fileURLWithPath: parent, isDirectory: true)
            .appendingPathComponent("LouppeCrashBoundary-\(UUID().uuidString)", isDirectory: true)
        let fixture = Fixture(operation: operation, root: root)
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: fixture.journals)
        }
        try fixture.prepare()

        let process = Process()
        process.executableURL = URL(fileURLWithPath: try XCTUnwrap(Bundle.main.executablePath))
        process.arguments = ["-XCTest", "LouppeTests.CrashBoundaryTests/testKilledProcess",
                             Bundle(for: Self.self).bundlePath]
        process.environment = ProcessInfo.processInfo.environment.merging([
            "LOUPPE_CRASH_OPERATION": operation.rawValue, "LOUPPE_CRASH_ROOT": root.path, "LOUPPE_CRASH_STEP": step
        ]) { $1 }
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let log = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        let killed = process.terminationReason == .uncaughtSignal && process.terminationStatus == SIGKILL
        if !killed {
            XCTAssertEqual(process.terminationStatus, 0, log)
            XCTAssertTrue(log.contains("Executed 1 test, with 0 failures"), log)
        }

        let journal = try fixture.journalAtDeath()
        for problem in fixture.recover() { XCTFail("\(operation) killed at \(step): \(problem)") }
        return killed ? journal : nil
    }
}

private enum FileWork: String {
    case copy, organize, move

    /// What the journal must say at some kill, in order. Change these lists
    /// when the checkpoints change on purpose.
    var journals: [String] {
        switch self {
        case .copy, .move: ["planned", "started", "staged", "completed", "committed"]
        // Organize takes its three files one at a time.
        case .organize: ["planned", "started", "staged", "completed",
                         "completed+started", "completed+staged", "completed",
                         "completed+started", "completed+staged", "completed", "committed"]
        }
    }
}

private struct Fixture {
    private static let foreignBytes = Data("someone else's file".utf8)
    private let operation: FileWork
    private let root, source, destination, raw, jpeg, foreign: URL
    /// Journals stay on the local system volume, as in production.
    let journals: URL

    init(operation: FileWork, root: URL) {
        self.operation = operation
        self.root = root
        source = root.appendingPathComponent("Photos", isDirectory: true)
        destination = root.appendingPathComponent("Destination", isDirectory: true)
        journals = URL(fileURLWithPath: "/private/tmp/\(root.lastPathComponent)-journals", isDirectory: true)
        raw = source.appendingPathComponent("A.NEF")
        jpeg = source.appendingPathComponent("A.JPG")
        // For Copy it takes the JPEG's natural name, so the pair needs a suffix.
        foreign = operation == .copy ? destination.appendingPathComponent("A.JPG")
            : source.appendingPathComponent("NOTES.TXT")
    }

    /// The JPEG is large enough for Copy to die halfway through its bytes.
    private static let originals: [String: Data] = {
        func bytes(_ count: Int, seed: UInt8) -> Data { Data((0..<count).map { UInt8(truncatingIfNeeded: $0 &* 31) &+ seed }) }
        return ["A.NEF": bytes(64 * 1_024, seed: 3), "A.JPG": bytes(8 * 1_048_576, seed: 7),
                "A.xmp": Data("<x:xmpmeta/>".utf8)]
    }()

    private var item: PhotoItem {
        PhotoItem(id: "A.NEF", primaryURL: raw, pairedURL: jpeg, captureDate: nil, cameraModel: nil, lensModel: nil,
                  fileSize: 64 * 1_024, pairedFileSize: 8 * 1_048_576, rating: .yes)
    }

    func prepare() throws {
        for folder in [source, destination] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        for (name, bytes) in Self.originals { try bytes.write(to: source.appendingPathComponent(name)) }
        try Self.foreignBytes.write(to: foreign)
    }

    func run(dyingAt step: String) throws {
        let flushes = Counter()
        let plan = operation == .organize ? try organizationPlan() : nil
        let partials = destination.path
        let files = DurableFileIO.observingSyncsForTesting({ _ in
            if flushes.next() == Int(step) { kill(getpid(), SIGKILL) }
        }) {
            switch operation {
            case .copy:
                return ExportWorker.copy([item], to: destination, journalDirectory: journals, isCancelled: {
                    // Asked between blocks, so the JPEG is partly written here.
                    if step == "data", (try? FileManager.default.contentsOfDirectory(atPath: partials))?
                        .contains(where: { $0.hasSuffix("-1.partial") }) == true { kill(getpid(), SIGKILL) }
                    return false
                }, progress: { _, _ in }).copiedFiles
            case .organize:
                return SourceOrganizationWorker.organize(plan!, journalDirectory: journals, progress: { _, _ in }).movedFiles
            case .move:
                return ExportWorker.move([item], to: destination, journalDirectory: journals, progress: { _, _ in }).movedFiles
            }
        }
        XCTAssertGreaterThanOrEqual(files, 2)
    }

    private func organizationPlan() throws -> SourceOrganizationPlan {
        let plan = try SourceOrganizationPlanner.makePlan(
            sourceFolder: source, selectedItems: [item], familyContextItems: [item],
            configuration: SourceOrganizationConfiguration(
                levels: [.init(kind: .decision, isEnabled: true)], dateGranularity: .day,
                existingFolderDepth: .topLevel, containerName: "Organized"),
            knownOriginFolderPathBytesByFileID: [:])
        XCTAssertTrue(plan.canExecute)
        return plan
    }

    /// How far the journal had come: its files' states without repeats, or
    /// `planned` before the first and `committed` once the operation is sealed.
    func journalAtDeath() throws -> String {
        let found = (try? FileManager.default.contentsOfDirectory(at: journals, includingPropertiesForKeys: nil)) ?? []
        guard let operation = found.first(where: { $0.pathExtension == "operation" }) else { return "none" }
        if FileManager.default.fileExists(atPath: operation.appendingPathComponent("committed").path) { return "committed" }
        let steps = try FileManager.default.contentsOfDirectory(
            at: operation.appendingPathComponent("steps"), includingPropertiesForKeys: nil)
        struct Step: Decodable { let state: FileOperationJournal.StepState }
        let states = try steps.filter { $0.pathExtension == "json" && !$0.lastPathComponent.hasPrefix(".") }
            .map { try JSONDecoder().decode(Step.self, from: Data(contentsOf: $0)).state.rawValue }
        return states.isEmpty ? "planned" : Set(states).sorted().joined(separator: "+")
    }

    /// Runs launch recovery twice and returns everything that is wrong afterwards.
    func recover() -> [String] {
        _ = FileOperationJournal.recoverPendingOperations(directory: journals)
        let pending = FileOperationJournal.hasPendingOperations(directory: journals)
        let second = FileOperationJournal.recoverPendingOperations(directory: journals)
        var problems: [String] = []
        if pending && second.unresolvedOperations == 0 { problems.append("a pending journal is not reported on retry") }
        if (try? Data(contentsOf: foreign)) != Self.foreignBytes { problems.append("someone else's file changed") }

        let files = regularFiles()
        // Death inside the ExFAT move probe, before any photo moves, leaves one
        // tiny probe file that no journal names.
        let probes = files.filter { $0.lastPathComponent.hasPrefix(".louppe-move-probe-") }
        if !probes.isEmpty { print("WARN_PROBE_LEFTOVER \(probes.map(\.lastPathComponent))") }
        let leftovers = files.filter { $0.lastPathComponent.hasPrefix(".louppe-") && !probes.contains($0) }
        if !pending && !leftovers.isEmpty { problems.append("recovery left \(leftovers.map(\.lastPathComponent))") }

        if operation == .copy {
            for (name, bytes) in Self.originals where !holds(source.appendingPathComponent(name), bytes) {
                problems.append("original \(name) changed")
            }
            let copied = (try? FileManager.default.contentsOfDirectory(at: destination, includingPropertiesForKeys: nil)) ?? []
            for file in copied where !file.lastPathComponent.hasPrefix(".") && file.lastPathComponent != "A.JPG"
                && !Self.originals.values.contains(where: { holds(file, $0) }) {
                problems.append("unexpected bytes in \(file.lastPathComponent)")
            }
        } else {
            for (name, bytes) in Self.originals {
                let copies = files.filter { holds($0, bytes) }
                if copies.count != 1 {
                    problems.append("\(name) found \(copies.count) times")
                } else if copies[0].lastPathComponent != name && !pending {
                    problems.append("\(name) renamed to \(copies[0].lastPathComponent)")
                }
            }
        }
        // Once nothing is pending, copying the same photo again must just work.
        if operation == .copy && !pending {
            let retry = ExportWorker.copy([item], to: destination, journalDirectory: journals, progress: { _, _ in })
            if retry.copiedFiles != 2 || retry.requiresRecovery { problems.append("retry failed: \(retry.failureMessage ?? "-")") }
        }
        return problems
    }

    private func holds(_ file: URL, _ bytes: Data) -> Bool { (try? Data(contentsOf: file)) == bytes }

    private func regularFiles() -> [URL] {
        let found = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey])
        return (found?.allObjects as? [URL] ?? []).filter {
            (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
                && !$0.lastPathComponent.hasPrefix("._")
        }
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func next() -> Int { lock.withLock { count += 1; return count } }
}
