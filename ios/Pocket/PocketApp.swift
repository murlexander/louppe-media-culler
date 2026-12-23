import SwiftUI

@main
struct PocketApp: App {
    @State private var model = PocketModel(file: Self.file)

    /// Tests keep their decisions apart from yours.
    private static var file: DecisionFile {
        guard let name = ProcessInfo.processInfo.environment["POCKET_STORE"] else { return .standard }
        return DecisionFile(url: URL.applicationSupportDirectory.appending(path: name))
    }

    var body: some Scene {
        WindowGroup {
            HomeScreen()
                .environment(model)
                .tint(.louppeAccent)
        }
    }
}
