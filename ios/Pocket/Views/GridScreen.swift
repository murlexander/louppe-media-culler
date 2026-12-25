import SwiftUI

/// Lets SwiftUI ask the grid where things are.
@MainActor final class GridProxy { weak var controller: GridController? }

struct GridView: UIViewControllerRepresentable {
    let scan: Scan
    let decisions: Decisions
    let focus: String?
    var onCard: [String: GridCell.CardState] = [:]
    var bars = UIEdgeInsets.zero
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
        controller.bars = bars
        controller.hold = hold
        controller.act = act
        controller.decide = decide
        controller.touched = { scan.isTouched = $0 }
        controller.densityChanged = { new in Task { @MainActor in density = new } }
        controller.update(days: scan.days, decisions: decisions, focus: focus, isGrouped: scan.isGrouped, onCard: onCard)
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
    @AppStorage(Scan.groupingKey) private var isGrouped = false
    @State private var scan: Scan
    @State private var proxy = GridProxy()
    @State private var viewing: Viewing?
    @State private var focus: String?
    @State private var showsPost = false
    @State private var showsAlbums = false
    @State private var showsImport = false
    @State private var notice: String?
    @State private var bars = UIEdgeInsets.zero

    init(source: Source, decisions: Decisions) {
        _scan = State(initialValue: Scan(source: source, decisions: decisions, isGrouped: UserDefaults.standard.bool(forKey: Scan.groupingKey)))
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
        .onChange(of: model.decisions) { scan.take(model.decisions) }
        .onChange(of: isGrouped) { scan.isGrouped = isGrouped }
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
        .task(id: isGrouped) {
            model.stopReadingAhead()
            guard !isOnCard else { return }
            await ImageLoader.shared.prepare(source.photos.map(\.id))
            scan.isGrouped = isGrouped
            await scan.read()
        }
        .task { await scan.readKinds() }
        // A card is read for grouping once its list is complete, and again when it has come back.
        .task(id: CardReading(state: session?.state, isGrouped: isGrouped)) {
            guard let session, session.state == .open else { return }
            await follow()
            scan.isGrouped = isGrouped
            await scan.read()
        }
        .onChange(of: session?.revision) { Task { await follow() } }
        .onAppear { session?.isShown = true }
        .onDisappear { if viewing == nil, let session { model.cards.left(session) } }
    }

    private struct CardReading: Equatable { var state: CardSession.State?, isGrouped: Bool }

    private var panel: some View {
        PostPanel(picks: picks, source: source, isImport: isOnCard, importCount: importCount, imported: importedPicks.count, album: { showsAlbums = true }) {
            if isOnCard { showsImport = true } else { showsAlbums = true }
        }
    }

    /// An import brings every photo marked Yes, so the sheet says which of them the filter hides.
    @ViewBuilder private var importSheet: some View {
        if let session { ImportSheet(session: session, shown: scan.filter.isOn ? Set(scan.days.flatMap(\.stacks).flatMap(\.photos).map(\.id)) : nil) }
    }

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
        if !isOnCard { await scan.readKinds(); await scan.read() }
    }

    /// A card's photos can go into an album once they are in the library.
    private var albumSheet: some View { AlbumSheet(picks: isOnCard ? importedPicks : picks, suggestedName: source.title) }

    private var subtitle: String {
        if let progress = scan.progress { return "Grouping \(progress) of \(source.photos.count)" }
        if let session, session.state == .listing {
            let videos = session.videoCount
            return CardWords.state(.listing, photos: session.photos.count - videos, videos: videos)
        }
        let counts = scan.counts, scenes = scan.stackCount == scan.photoCount ? "" : " in \(scan.stackCount) scenes"
        switch (scan.filter.what, scan.filter.mark) {
        case (.all, nil): return CardWords.count(counts.photos, counts.videos) + scenes
        case (.hidden, nil): return counts.matching == 1 ? "1 hidden picture" : "\(counts.matching) hidden pictures"
        case (.everything, nil): return "\(CardWords.count(counts.matching)), \(counts.hiddenCount) of them usually hidden"
        default: return "\(scan.filter.name(besidePairs: counts.hasPairs)), \(counts.matching) of \(scan.filter.what == .hidden ? counts.hiddenCount : scan.filter.what == .everything ? counts.total + counts.hiddenCount : counts.total)\(scenes)"
        }
    }

    @ViewBuilder private var grid: some View {
        ZStack {
            GridView(scan: scan, decisions: model.decisions, focus: focus, onCard: onCard, bars: bars, proxy: proxy, density: $density,
                     hold: { hold.current = $0 },
                     act: act, decide: { photo, decision in model.change { $0.mark([photo.id], decision) } })
                .ignoresSafeArea()
            if scan.days.isEmpty {
                if let session, source.photos.isEmpty { CardEmpty(session: session) } else if scan.filter.isOn { FilterEmpty(filter: scan.filter, counts: scan.counts) { scan.filter = GridFilter() } } else { empty }
            }
        }
        .overlay(alignment: .bottom) {
            VStack(spacing: 6) {
                // Large text leaves no room for this under the title.
                if textSize.isAccessibilitySize, scan.progress != nil { Text(subtitle).font(.body).padding(10).background(.regularMaterial, in: .capsule).dynamicTypeSize(.accessibility1) }
                Notices(text: $notice)
            }
            .padding(.bottom, 6)
        }
        .safeAreaBar(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
                if !source.photos.isEmpty {
                    if let session { CardBanner(session: session) }
                    FilterRow(counts: scan.counts, filter: $scan.filter)
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { bars.top = $0 }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                if let session, let progress = model.cards.importer.progress, model.cards.importer.isBusy(with: session) {
                    Button { showsImport = true } label: { ImportLine(progress: progress).padding(.horizontal, 16).padding(.vertical, 10).background(.regularMaterial) }.buttonStyle(.plain)
                }
                if !isWide && !source.photos.isEmpty {
                    Tray(picks: picks, canUndo: canUndo, isImport: isOnCard, isGrouped: isGrouped, importCount: importCount, imported: importedPicks.count, undo: undo, open: { showsPost = true },
                         start: { showsImport = true }, album: { showsAlbums = true })
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { bars.bottom = $0 }
        }
    }

    @ViewBuilder private var empty: some View {
        if scan.counts.hiddenCount > 0 {
            ContentUnavailableView {
                Label("No Camera Photos", systemImage: "camera")
            } description: {
                Text(Self.describe(scan.counts.hidden)).foregroundStyle(Color.quiet)
            } actions: {
                Button("Show Hidden Pictures") { scan.filter.what = .hidden }.buttonStyle(.glass)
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
            Toggle(isOn: grouping) { Label("Group Similar", systemImage: "square.stack") }.accessibilityIdentifier("group")
        }
        ToolbarItem(placement: .topBarTrailing) {
            Menu("More", systemImage: "ellipsis") {
                // Import stands beside the picks while something is left to import. After that, this way
                // leads to the other file of a pair and to photos the library no longer shows.
                if isOnCard, picks.isEmpty, !model.picks(in: scan.ids).isEmpty { Section { Button("Import", systemImage: "square.and.arrow.down") { showsImport = true } } }
                if scan.counts.hiddenCount > 0 {
                    Toggle(isOn: Binding { scan.filter.what == .everything } set: { scan.filter = GridFilter(what: $0 ? .everything : .all) }) {
                        Text("Hidden Pictures Among the Photos")
                        Text(Self.describe(scan.counts.hidden))
                        Image(systemName: "eye")
                    }
                }
                Section {
                    Button("Larger Tiles", systemImage: "plus.magnifyingglass") { proxy.controller?.setDensity(density - 1) }
                        .disabled(density == 0)
                    Button("Smaller Tiles", systemImage: "minus.magnifyingglass") { proxy.controller?.setDensity(density + 1) }
                        .disabled(density == GridController.sides.count - 1)
                }
            }
        }
    }

    private var grouping: Binding<Bool> {
        Binding { isGrouped } set: { new in
            isGrouped = new
            notice = new ? "Similar photos share a tile" : "Every photo has its own tile"
        }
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
        guard scan.filter.isOn else {
            scan.isTouched = false
            proxy.controller?.reveal(last.id, animated: false)
            if focus != nil { focus = last.id }
            return
        }
        // Photos marked in the viewer leave a filter for unmarked ones now, and the last one may be among them.
        scan.take(model.decisions)
        scan.settle()
        scan.isTouched = false
        // After the grid has taken in the change.
        DispatchQueue.main.async {
            guard let controller = proxy.controller, let tile = controller.tile(of: last.id, near: last.date) else { return }
            controller.reveal(tile, animated: false)
            if focus != nil { focus = tile }
        }
    }

    /// The viewer fades over the grid by itself; the system's slide would hide that nothing moved.
    private func withoutSlide(_ change: () -> Void) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction, change)
    }

    private func undo() {
        guard let undone = model.undo(in: scan.ids) else { return }
        scan.take(model.decisions)
        let ids = Set(undone.ids)
        guard let stack = scan.days.lazy.flatMap(\.stacks).first(where: { $0.photos.contains { ids.contains($0.id) } }) else {
            notice = undone.text + (undone.ids.count == 1 ? ". The filter hides it." : ". The filter hides them.")
            return
        }
        notice = undone.text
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
            Key("Show All", "a") { scan.filter = GridFilter() },
            Key("Photos", "p") { if scan.counts.offersMedia { scan.filter.toggle(.photos) } },
            Key("Videos", "v") { if scan.counts.offersMedia { scan.filter.toggle(.videos) } },
            Key("Unmarked", "u") { scan.filter.toggle(.unmarked) },
            Key("Marked Yes", "y") { scan.filter.toggle(.yes) },
            Key("Marked No", "n") { scan.filter.toggle(.no) },
            Key("Group Similar", "g") { grouping.wrappedValue.toggle() },
            Key("Larger Tiles", "+", .command) { proxy.controller?.setDensity(density - 1) },
            Key("Smaller Tiles", "-", .command) { proxy.controller?.setDensity(density + 1) },
        ])
    }
}

struct Viewing: Identifiable {
    let id = UUID()
    let photo: String
}
