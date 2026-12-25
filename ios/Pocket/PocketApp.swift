import SwiftUI

@main
struct PocketApp: App {
    @State private var model = PocketModel(file: Self.file, cards: Self.cards)

    /// Tests keep their decisions apart from yours, and start at the usual tile size without grouping.
    /// `POCKET_GROUP` is 1 for a start with grouping, and `keep` to find it as the last run left it.
    private static var file: DecisionFile {
        guard let name = ProcessInfo.processInfo.environment["POCKET_STORE"] else { return .standard }
        UserDefaults.standard.removeObject(forKey: "density")
        let group = ProcessInfo.processInfo.environment["POCKET_GROUP"]
        if group != "keep" { UserDefaults.standard.set(group == "1", forKey: Scan.groupingKey) }
        return DecisionFile(url: URL.applicationSupportDirectory.appending(path: name))
    }

    private static var cards: CardCenter {
        #if DEBUG
        if let finder = FolderFinder() {
            // The imports of one test say nothing about the next.
            let name = (ProcessInfo.processInfo.environment["POCKET_STORE"] ?? "test") + "-imports.jsonl"
            let store: any PhotoStore = ProcessInfo.processInfo.environment["POCKET_FORGET"] == nil ? PhotosStore() : ForgetfulStore()
            return CardCenter(finder: finder, importer: Importer(journal: ImportJournal(url: URL.applicationSupportDirectory.appending(path: name)), store: store))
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
