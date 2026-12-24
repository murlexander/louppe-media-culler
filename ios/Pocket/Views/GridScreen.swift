import SwiftUI

/// Lets SwiftUI ask the grid where things are.
@MainActor final class GridProxy { weak var controller: GridController? }

struct GridView: UIViewControllerRepresentable {
    let scan: Scan
    let decisions: Decisions
    let focus: String?
    let note: DayHeader.Note?
    var onCard: [String: GridCell.CardState] = [:]
    let proxy: GridProxy
    @Binding var density: Int
    var hold: (GridController.Holding?) -> Void
    var act: (Stack, GridAction) -> Void
    var decide: (Photo, Decision) -> Void

    func makeUIViewController(context: Context) -> GridController {
        let controller = GridController(density: density)
        proxy.controller = controller
        return controller
    }

    func updateUIViewController(_ controller: GridController, context: Context) {
        controller.hold = hold
        controller.act = act
        controller.decide = decide
        controller.touched = { scan.isTouched = $0 }
        controller.densityChanged = { new in Task { @MainActor in density = new } }
        controller.update(days: scan.days, decisions: decisions, focus: focus, note: note, onCard: onCard)
    }
}

/// One source: the grid, and the post growing under or beside it.
struct GridScreen: View {
    @Environment(PocketModel.self) private var model
    @Environment(HoldState.self) private var hold
    @Environment(\.horizontalSizeClass) private var widthClass
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage("density") private var density = 2
    @State private var scan: Scan
    @State private var proxy = GridProxy()
    @State private var viewing: Viewing?
    @State private var focus: String?
    @State private var showsPost = false
    @State private var showsAlbums = false
    @State private var showsImport = false
    @State private var notice: String?

    init(source: Source, decisions: Decisions) {
        _scan = State(initialValue: Scan(source: source, decisions: decisions))
    }

    private var source: Source { scan.source }
    /// The card these photos are on.
    private var session: CardSession? { source.card.flatMap(model.cards.session) }
    private var isOnCard: Bool { source.card != nil }
    /// Of a card, only those that still have to be imported.
    private var picks: [String] {
        let picks = model.picks(in: scan.ids)
        guard isOnCard else { return picks }
        let imported = model.cards.importer.imported
        return picks.filter { imported[$0] == nil }
    }
    /// Of a card, the picks that an import would bring now, and those in the library by their names there.
    private var post: CardPost? { session.map { CardPost($0, model: model) } }
    private var importedPicks: [String] { post?.assets ?? [] }
    private var importCount: Int { post?.open.count ?? 0 }
    private var canUndo: Bool { model.decisions.canUndo(in: scan.ids) }
    private var isWide: Bool { widthClass == .regular }
    private var isCovered: Bool { viewing != nil || showsPost || showsAlbums || showsImport }

    var body: some View {
        HStack(spacing: 0) {
            grid
            if isWide {
                Divider().ignoresSafeArea()
                panel.frame(width: 300)
            }
        }
        .ignoresSafeArea(.keyboard)
        .navigationTitle(source.title)
        .navigationSubtitle(textSize.isAccessibilitySize ? "" : subtitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbar }
        // The hold is dark in either appearance, and the clock must stay readable on it.
        .toolbarColorScheme(hold.current == nil ? colorScheme : .dark, for: .navigationBar)
        .background { keys }
        .onChange(of: model.decisions.order) { scan.picks = Set(model.decisions.order) }
        .onChange(of: model.decisions.groups) { scan.groups = model.decisions.groups }
        .onChange(of: model.revision) { Task { await follow() } }
        .fullScreenCover(item: $viewing) { start in
            ViewerScreen(scan: scan, photo: start.photo) { last, words in
                close(at: last)
                if let words { notice = words }
            }
            .presentationBackground(.clear)
        }
        .sheet(isPresented: $showsPost) {
            NavigationStack {
                panel
                    .navigationTitle(isOnCard ? "To Import" : "Post").navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { showsPost = false } } }
                    .sheet(isPresented: Binding(get: { showsAlbums && showsPost }, set: { showsAlbums = $0 })) { albumSheet }
                    .sheet(isPresented: Binding(get: { showsImport && showsPost }, set: { showsImport = $0 })) { importSheet }
            }
        }
        .sheet(isPresented: Binding(get: { showsImport && !showsPost }, set: { showsImport = $0 })) { importSheet }
        // With everything imported, the list of what to import has nothing left to show.
        .onChange(of: showsImport) { if !showsImport, isOnCard, picks.isEmpty { showsPost = false } }
        .sheet(isPresented: Binding(get: { showsAlbums && !showsPost }, set: { showsAlbums = $0 })) { albumSheet }
        .task {
            model.stopReadingAhead()
            guard !isOnCard else { return }
            await ImageLoader.shared.prepare(source.photos.map(\.id))
            await scan.read()
        }
        // A card is read once its list is complete, and again when it has come back.
        .task(id: session?.state) {
            guard let session, session.state == .open else { return }
            await follow()
            await scan.read()
        }
        .onChange(of: session?.revision) { Task { await follow() } }
        .onAppear { session?.isShown = true }
        .onDisappear { if viewing == nil, let session { model.cards.left(session) } }
    }

    private var panel: some View {
        PostPanel(picks: picks, source: source, isImport: isOnCard, importCount: importCount, imported: importedPicks.count, album: { showsAlbums = true }) {
            if isOnCard { showsImport = true } else { showsAlbums = true }
        }
    }

    @ViewBuilder private var importSheet: some View { if let session { ImportSheet(session: session) } }

    /// Badges on tiles.
    private var onCard: [String: GridCell.CardState] {
        guard isOnCard else { return [:] }
        let imported = model.cards.importer.imported
        var states: [String: GridCell.CardState] = [:]
        for id in scan.ids where imported[id] != nil { states[id] = .imported }
        for id in CardPictures.shared.unreadable where scan.ids.contains(id) { states[id] = .unreadable }
        return states
    }

    /// Photos has changed underneath: photos edited, deleted or new.
    private func follow() async {
        let now = await model.current(source)
        guard now.photos != source.photos else { return }
        await ImageLoader.shared.prepare(now.photos.map(\.id))
        scan.update(now)
        // A card is read when its list is complete.
        if !isOnCard { await scan.read() }
    }

    /// A card's photos can go into an album once they are in the library.
    private var albumSheet: some View { AlbumSheet(picks: isOnCard ? importedPicks : picks, suggestedName: source.title) }

    private var subtitle: String {
        if let progress = scan.progress { return "Grouping \(progress) of \(source.photos.count)" }
        if let session, session.state == .listing {
            let videos = session.videoCount
            return CardWords.state(.listing, photos: session.photos.count - videos, videos: videos)
        }
        let photos = scan.filtered.shown.count
        if scan.show == .hidden { return photos == 1 ? "1 hidden picture" : "\(photos) hidden pictures" }
        let videos = scan.filtered.shown.count { $0.duration != nil }
        let text = CardWords.count(photos - videos, videos)
        return scan.stackCount == photos ? text : "\(text) in \(scan.stackCount) scenes"
    }

    @ViewBuilder private var grid: some View {
        ZStack {
            GridView(scan: scan, decisions: model.decisions, focus: focus, note: note, onCard: onCard, proxy: proxy, density: $density,
                     hold: { hold.current = $0 },
                     act: act, decide: { photo, decision in model.change { $0.mark([photo.id], decision) } })
                .ignoresSafeArea()
            if scan.days.isEmpty { if let session { CardEmpty(session: session) } else { empty } }
        }
        .overlay(alignment: .bottom) {
            VStack(spacing: 6) {
                // Large text leaves no room for this under the title.
                if textSize.isAccessibilitySize, scan.progress != nil { Text(subtitle).font(.body).padding(10).background(.regularMaterial, in: .capsule).dynamicTypeSize(.accessibility1) }
                Notices(text: $notice)
            }
            .padding(.bottom, 6)
        }
        .safeAreaInset(edge: .top, spacing: 0) { if let session, !scan.days.isEmpty { CardBanner(session: session) } }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                if let session, let progress = model.cards.importer.progress, model.cards.importer.isBusy(with: session) {
                    Button { showsImport = true } label: { ImportLine(progress: progress).padding(.horizontal, 16).padding(.vertical, 10).background(.regularMaterial) }.buttonStyle(.plain)
                }
                if !isWide && !source.photos.isEmpty {
                    Tray(picks: picks, canUndo: canUndo, isImport: isOnCard, importCount: importCount, imported: importedPicks.count, undo: undo, open: { showsPost = true },
                         start: { showsImport = true }, album: { showsAlbums = true })
                }
            }
        }
    }

    /// How many pictures the filter leaves out, on the grid itself, with a tap that shows them.
    private var note: DayHeader.Note? {
        let count = scan.filtered.hiddenCount
        guard count > 0, scan.progress == nil else { return nil }
        return switch scan.show {
        case .cameraOnly: DayHeader.Note(text: "\(count) hidden") { scan.show = .hidden }
        case .hidden: DayHeader.Note(text: "Back to photos") { scan.show = .cameraOnly }
        case .everything: DayHeader.Note(text: "Hide \(count)") { scan.show = .cameraOnly }
        }
    }

    @ViewBuilder private var empty: some View {
        if scan.filtered.hiddenCount > 0 {
            ContentUnavailableView {
                Label("No Camera Photos", systemImage: "camera")
            } description: {
                Text(Self.describe(scan.filtered.hidden)).foregroundStyle(Color.quiet)
            } actions: {
                Button("Show Hidden Pictures") { scan.show = .hidden }.buttonStyle(.glass)
            }
        } else {
            ContentUnavailableView("No Photos", systemImage: "photo.on.rectangle", description: Text("Nothing was taken on these days.").foregroundStyle(Color.quiet))
        }
    }

    static func describe(_ hidden: [PhotoKind: Int]) -> String {
        let parts = [PhotoKind.screenshot, .receipt, .saved].compactMap { kind -> String? in
            guard let count = hidden[kind], count > 0 else { return nil }
            return switch kind {
            case .screenshot: count == 1 ? "1 screenshot" : "\(count) screenshots"
            case .receipt: count == 1 ? "1 receipt" : "\(count) receipts"
            default: count == 1 ? "1 saved picture" : "\(count) saved pictures"
            }
        }
        return parts.isEmpty ? "Nothing hidden" : parts.formatted(.list(type: .and)) + " hidden"
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        if isWide {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Undo", systemImage: "arrow.uturn.backward", action: undo).disabled(!canUndo)
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Menu("Show", systemImage: "line.3.horizontal.decrease") {
                // Import stands beside the picks while something is left to import. After that, this way
                // leads to the other file of a pair and to photos the library no longer shows.
                if isOnCard, picks.isEmpty, !model.picks(in: scan.ids).isEmpty { Section { Button("Import", systemImage: "square.and.arrow.down") { showsImport = true } } }
                Toggle(isOn: showing(.cameraOnly)) {
                    Text("Camera Photos")
                    if scan.filtered.hiddenCount > 0 { Text(Self.describe(scan.filtered.hidden)) }
                    Image(systemName: "camera")
                }
                if scan.filtered.hiddenCount > 0 { Toggle(isOn: showing(.hidden)) { Label("Hidden Pictures", systemImage: "eye.slash") } }
                Toggle(isOn: showing(.everything)) { Label("Everything", systemImage: "photo.on.rectangle") }
                Section {
                    Button("Larger Tiles", systemImage: "plus.magnifyingglass") { proxy.controller?.setDensity(density - 1) }
                        .disabled(density == 0)
                    Button("Smaller Tiles", systemImage: "minus.magnifyingglass") { proxy.controller?.setDensity(density + 1) }
                        .disabled(density == GridController.sides.count - 1)
                }
            }
        }
    }

    private func showing(_ show: Show) -> Binding<Bool> {
        Binding { scan.show == show } set: { if $0 { scan.show = show } }
    }

    // MARK: Actions

    /// Marks go to the shot the tile shows, as in the hold. Shots behind it stay as they are.
    private func act(_ stack: Stack, _ action: GridAction) {
        let shown = stack.cover(model.decisions).id
        switch action {
        case .open:
            focus = focus == nil ? nil : stack.id
            scan.isTouched = true
            withoutSlide { viewing = Viewing(photo: shown) }
        case .yes: model.change { $0.mark([shown], .yes) }
        case .no: model.change { $0.mark([shown], .no) }
        case .clear: model.change { $0.mark([shown], nil) }
        }
    }

    private func close(at last: Stack) {
        withoutSlide { viewing = nil }
        scan.isTouched = false
        proxy.controller?.reveal(last.id, animated: false)
        if focus != nil { focus = last.id }
    }

    /// The viewer fades over the grid by itself; the system's slide would hide that nothing moved.
    private func withoutSlide(_ change: () -> Void) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction, change)
    }

    private func undo() {
        guard let undone = model.undo(in: scan.ids) else { return }
        notice = undone.text
        scan.groups = model.decisions.groups
        let ids = Set(undone.ids)
        guard let stack = scan.days.lazy.flatMap(\.stacks).first(where: { $0.photos.contains { ids.contains($0.id) } }) else { return }
        // After the grid has taken in the change.
        DispatchQueue.main.async { proxy.controller?.point(to: stack.id) }
    }

    // MARK: Keyboard

    private var focused: Stack? { focus.flatMap { id in scan.days.lazy.flatMap(\.stacks).first { $0.id == id } } }

    private func move(_ direction: UIKeyboardHIDUsage) { focus = proxy.controller?.neighbour(of: focus, direction) }

    private func toggle(_ decision: Decision) {
        guard let stack = focused else { return }
        act(stack, model.decisions[stack.cover(model.decisions).id] == decision ? .clear : decision == .yes ? .yes : .no)
    }

    private var keys: some View {
        KeyCommands(isEnabled: !isCovered, keys: [
            Key("Yes", "f") { toggle(.yes) },
            Key("No", "d") { toggle(.no) },
            Key("Open", " ") { focused.map { act($0, .open) } },
            Key("Undo", "z") { undo() },
            Key("Undo", "z", .command) { undo() },
            Key("Left", UIKeyCommand.inputLeftArrow) { move(.keyboardLeftArrow) },
            Key("Right", UIKeyCommand.inputRightArrow) { move(.keyboardRightArrow) },
            Key("Up", UIKeyCommand.inputUpArrow) { move(.keyboardUpArrow) },
            Key("Down", UIKeyCommand.inputDownArrow) { move(.keyboardDownArrow) },
            Key("Larger Tiles", "+", .command) { proxy.controller?.setDensity(density - 1) },
            Key("Smaller Tiles", "-", .command) { proxy.controller?.setDensity(density + 1) },
        ])
    }
}

struct Viewing: Identifiable {
    let id = UUID()
    let photo: String
}
