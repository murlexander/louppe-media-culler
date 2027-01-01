import Foundation

/// Where files of a camera lie while they are looked at. Whoever makes a copy removes it, unless iOS ends the app
/// first, and one video may be several GB. So the next run removes them. The name says which run a copy belongs to.
enum CameraCopies {
    private static let run = UUID().uuidString
    private static let kinds = ["camera", "video"]

    static func place(_ kind: String) -> URL { URL.temporaryDirectory.appending(path: "\(kind)-\(run)-\(UUID().uuidString)") }

    /// Never one of this run.
    @concurrent static func removeOld() async {
        let folder = URL.temporaryDirectory
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where kinds.contains(where: { name.hasPrefix($0 + "-") && !name.hasPrefix("\($0)-\(run)") }) {
            try? FileManager.default.removeItem(at: folder.appending(path: name))
        }
    }
}
