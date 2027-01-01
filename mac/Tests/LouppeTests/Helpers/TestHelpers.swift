import XCTest

/// Waits until `condition` holds. At the deadline it fails and throws, so the
/// rest of the test doesn't run on a state it never reached.
func waitUntil(
    _ state: String = "the expected state", timeout: Duration = .seconds(5),
    isolation: isolated (any Actor)? = #isolation, file: StaticString = #filePath, line: UInt = #line,
    _ condition: () async throws -> Bool
) async throws {
    let deadline = ContinuousClock.now.advanced(by: timeout)
    while try await !condition() {
        guard ContinuousClock.now < deadline else {
            XCTFail("Timed out waiting for \(state)", file: file, line: line)
            throw CancellationError()
        }
        try await Task.sleep(for: .milliseconds(5))
    }
}

extension XCTestCase {
    /// A new folder that is deleted after the test.
    func temporaryFolder(_ name: String = "Test") throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("Louppe-\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }
}

/// Settings of their own.
func temporaryDefaults() -> UserDefaults { UserDefaults(suiteName: temporaryDefaultsName())! }

/// A name that is a path in the temporary folder. macOS writes a file for every other name into
/// Library/Preferences, and writes it again after the tests have exited if they delete it.
func temporaryDefaultsName() -> String { TemporaryDefaults.folder.appending(path: UUID().uuidString).path }

private final class TemporaryDefaults: NSObject, XCTestObservation {
    static let folder: URL = {
        let folder = FileManager.default.temporaryDirectory.appending(path: "LouppeTests-Settings-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        XCTestObservationCenter.shared.addTestObserver(TemporaryDefaults())
        return folder
    }()

    func testBundleDidFinish(_ testBundle: Bundle) { try? FileManager.default.removeItem(at: Self.folder) }
}
