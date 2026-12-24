import SwiftUI

@main
struct PocketApp: App {
    @State private var model = PocketModel(file: Self.file, cards: Self.cards)

    /// Tests keep their decisions apart from yours, and start at the usual tile size.
    private static var file: DecisionFile {
        guard let name = ProcessInfo.processInfo.environment["POCKET_STORE"] else { return .standard }
        UserDefaults.standard.removeObject(forKey: "density")
        return DecisionFile(url: URL.applicationSupportDirectory.appending(path: name))
    }

    private static var cards: CardCenter {
        #if DEBUG
        if let finder = FolderFinder() {
            // The imports of one test say nothing about the next.
            let name = (ProcessInfo.processInfo.environment["POCKET_STORE"] ?? "test") + "-imports.jsonl"
            return CardCenter(finder: finder, importer: Importer(journal: ImportJournal(url: URL.applicationSupportDirectory.appending(path: name))))
        }
        #endif
        return CardCenter(finder: CameraFinder(), importer: Importer())
    }

    var body: some Scene {
        WindowGroup {
            HomeScreen()
                .environment(model)
                .tint(.louppeAccent)
        }
    }
}
