import SwiftUI

@main
struct LouppeApp: App {
    @State private var model: LouppeModel
    @State private var support: Support
    @State private var tips: Tips
    @State private var counts: Counts
    @State private var colors: Colors

    init() {
        LaunchLog.mark(.app)
        let support = Self.support, counts = Self.counts, colors = Colors(defaults: Self.defaults), tips = Tips(shop: Self.shop, defaults: Self.defaults, tipped: support.end)
        // Nothing is read up to here, because iOS may do this much before the device is unlocked for the first time.
        let model = LouppeModel(file: Self.file, cards: Self.cards, isEarly: true)
        model.gaveMark = { support.sorted(); counts.happened(.firstMark) }
        model.reached = counts.happened
        Launch.whenOpened {
            // At once, while iOS still puts up the first screen. That screen would begin it more than a tenth of a second later.
            model.begin()
            colors.recall()
            LaunchLog.mark(.model)
            Task {
                // What the first frame does not show would only hold it up: cards and cameras, then the letter and the counts.
                await Launch.firstFrame()
                model.cards.start()
                support.begin()
                counts.begin()
                // Nobody waits for StoreKit or the server, so they come when Home has everything.
                await model.opening?.value
                tips.begin()
                counts.sendNext()
                await CameraCopies.removeOld()
            }
        }
        _model = State(initialValue: model)
        _support = State(initialValue: support)
        _counts = State(initialValue: counts)
        _tips = State(initialValue: tips)
        _colors = State(initialValue: colors)
    }

    /// Tests get no letter unless `POCKET_LETTER` asks for one: `first` or `again`.
    private static var support: Support {
        #if DEBUG
        let environment = ProcessInfo.processInfo.environment
        if environment["POCKET_STORE"] != nil {
            guard let letter = environment["POCKET_LETTER"], let defaults = UserDefaults(suiteName: "letter-test") else { return Support(defaults: nil) }
            var history = LetterHistory()
            for day in 60..<65 { _ = history.sorted(at: Date(timeIntervalSinceNow: -86_400 * Double(day)), calendar: .current) }
            if letter == "again" { history.lastLetter = Date(timeIntervalSinceNow: -86_400 * 66) }
            defaults.set(try? JSONEncoder().encode(history), forKey: Support.key)
            return Support(defaults: defaults)
        }
        #endif
        return Support(defaults: .standard)
    }

    /// Tests keep no counts unless `POCKET_COUNTS` asks for the question. Only the App Store version sends any.
    private static var counts: Counts {
        #if DEBUG
        let environment = ProcessInfo.processInfo.environment
        guard environment["POCKET_STORE"] != nil else { return Counts(defaults: .standard) }
        guard environment["POCKET_COUNTS"] != nil, let defaults = UserDefaults(suiteName: "counts-test") else { return Counts(defaults: nil) }
        var history = CountHistory()
        history.dates[.firstMark] = Date(timeIntervalSinceNow: -86_400)
        defaults.set(try? JSONEncoder().encode(history), forKey: Counts.key)
        return Counts(defaults: defaults)
        #else
        return Counts(defaults: .standard, send: CountServer.send)
        #endif
    }

    /// Tests start without a tip, and in lavender.
    private static var defaults: UserDefaults? {
        #if DEBUG
        if ProcessInfo.processInfo.environment["POCKET_STORE"] != nil { return nil }
        #endif
        return .standard
    }

    private static var shop: any TipShop {
        #if DEBUG
        if let shop = ScriptedShop() { return shop }
        #endif
        return AppleShop()
    }

    /// Tests keep their decisions apart from yours, and start at the usual tile size without grouping.
    /// `POCKET_GROUP` is 1 for a start with grouping, and `keep` to find it as the last run left it.
    /// `POCKET_SEPARATE` is 0 for RAW and JPEG as one photo, 1 for two, and `keep`. Without it nothing was chosen yet.
    private static var file: DecisionFile {
        #if DEBUG
        guard let name = ProcessInfo.processInfo.environment["POCKET_STORE"] else { return .standard }
        UserDefaults.standard.removeObject(forKey: "tile size")
        let group = ProcessInfo.processInfo.environment["POCKET_GROUP"]
        if group != "keep" { UserDefaults.standard.set(group == "1", forKey: Scan.groupingKey) }
        let separate = ProcessInfo.processInfo.environment["POCKET_SEPARATE"]
        if separate != "keep" { UserDefaults.standard.set(separate.map { $0 == "1" }, forKey: CardCenter.separateKey) }
        return DecisionFile(url: URL.applicationSupportDirectory.appending(path: name))
        #else
        return .standard
        #endif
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
                .environment(support)
                .environment(tips)
                .environment(counts)
                .environment(colors)
                .tint(.louppeAccent)
                .onAppear { Launch.drew() }
        }
        .commands { MenuCommands() }
    }
}
