import SwiftUI

@main
struct PocketApp: App {
    @State private var model = Self.start()

    private static func start() -> PocketModel {
        let model = PocketModel(file: file, cards: cards)
        model.cards.isSeparate = UserDefaults.standard.bool(forKey: CardCenter.separateKey)
        return model
    }

    /// Tests keep their decisions apart from yours, and start at the usual tile size without grouping.
    /// `POCKET_GROUP` is 1 for a start with grouping, and `keep` to find it as the last run left it.
    /// `POCKET_SEPARATE` is the same for RAW and JPEG as two photos.
    private static var file: DecisionFile {
        guard let name = ProcessInfo.processInfo.environment["POCKET_STORE"] else { return .standard }
        UserDefaults.standard.removeObject(forKey: "density")
        let group = ProcessInfo.processInfo.environment["POCKET_GROUP"]
        if group != "keep" { UserDefaults.standard.set(group == "1", forKey: Scan.groupingKey) }
        let separate = ProcessInfo.processInfo.environment["POCKET_SEPARATE"]
        if separate != "keep" { UserDefaults.standard.set(separate == "1", forKey: CardCenter.separateKey) }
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
