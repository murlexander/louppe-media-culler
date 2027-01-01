import Foundation

/// The `mac/` folder of this checkout.
let repositoryRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()

/// An app source file by name, wherever it lies below `Sources/Louppe`, so
/// that files can move. Fails when the name matches no file or several.
func appSourceFile(_ name: String) throws -> URL {
    let files = FileManager.default.enumerator(
        at: repositoryRoot.appendingPathComponent("Sources/Louppe"), includingPropertiesForKeys: nil)
    let matches = (files?.allObjects as? [URL] ?? []).filter { $0.lastPathComponent == name }
    guard matches.count == 1 else {
        throw CocoaError(.fileNoSuchFile, userInfo: [
            NSLocalizedDescriptionKey: "\(matches.count) files named \(name) below Sources/Louppe, not one"])
    }
    return matches[0]
}

func appSource(_ name: String) throws -> String {
    try String(contentsOf: appSourceFile(name), encoding: .utf8)
}
