import Foundation

/// Homes for rebuildable, identity-validated caches. XCTest processes
/// get one disposable root each, so test runs can neither evict nor pollute a
/// person's caches. Packaged builds share the user root.
enum RebuildableCacheLocation {
    static let isTestHost: Bool = {
        return Bundle.allBundles.contains { $0.bundleURL.pathExtension == "xctest" }
            || NSClassFromString("XCTestCase") != nil
    }()

    /// Stable within one process so tests can still observe warm reuse.
    static let root: URL? = {
        if isTestHost {
            return FileManager.default.temporaryDirectory.appendingPathComponent(
                "Louppe-TestCaches-\(ProcessInfo.processInfo.processIdentifier)-\(UUID().uuidString)",
                isDirectory: true)
        }
        return FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
    }()
}
