import SwiftUI

/// Lets SwiftUI ask the grid where things are, and the grid say which days are in view.
@MainActor @Observable final class GridProxy {
    @ObservationIgnored weak var controller: GridController?
    /// Carries a photo between its tile and the viewer.
    @ObservationIgnored let flight = Flight()
    /// Nil at the end of the grid. Only `TitleLine` reads it, because it changes while the grid scrolls.
    var dates: String?
    /// A photo is held, with Yes, No and Delete above it. Only the keys read it, so that the first frame of a
    /// hold does not draw the grid's screen again.
    var isHolding = false
    @ObservationIgnored let panel = PanelWay()
}

/// The filter panel's way out. iOS says that it is gone only when the last of it stands still, more than a second
/// after the tap beside it, and keeps every touch and every other page off the screen until then.
@MainActor final class PanelWay {
    fileprivate(set) var isLeaving = false
    private var next: (() -> Void)?

    /// Does this now, or as soon as the panel is gone.
    func whenGone(_ then: @escaping () -> Void) { if isLeaving { next = then } else { then() } }

    fileprivate func leaves(_ panel: UIViewController) {
        isLeaving = true
        var view: UIView? = panel.viewIfLoaded
        while let above = view?.superview, !(above is UIWindow) { view = above }
        view?.isUserInteractionEnabled = false
    }

    fileprivate func left() {
        // SwiftUI hears of it after this, and would take a panel that is opened now for the old one.
        DispatchQueue.main.async { [self] in
            isLeaving = false
            let then = next
            next = nil
            then?()
        }
    }
}

/// Closes the panel at a tap beside it while it still opens, for a second. iOS hears such a tap only after that.
private final class TapBeside: UIGestureRecognizer {
    weak var panel: UIView?
    var close: () -> Void = {}

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        if let touch = touches.first, let panel, !panel.bounds.contains(touch.location(in: panel)) { close() }
        state = .failed
    }
}

/// Lies in the panel, because UIKit tells only a controller that the panel begins to go.
private final class PanelMark: UIViewController {
    var way: PanelWay?, leaves: () -> Void = {}
    private weak var panel: UIViewController?
    private let beside = TapBeside()

    override func viewIsAppearing(_ animated: Bool) {
        super.viewIsAppearing(animated)
        var top: UIViewController = self
        while let above = top.parent { top = above }
        panel = top
        (beside.panel, beside.close, beside.cancelsTouchesInView) = (top.view, leaves, false)
        view.window?.addGestureRecognizer(beside)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        beside.view?.removeGestureRecognizer(beside)
        // A tap on the bar beside the panel closes it too. iOS lets those through to the bar.
        panel?.popoverPresentationController?.passthroughViews = nil
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        beside.view?.removeGestureRecognizer(beside)
        guard let panel, panel.isBeingDismissed else { return }
        let goes = { [weak self] in
            self?.way?.leaves(panel)
            self?.leaves()
        }
        // The system's own pull can still be let go too early, and then the panel stays.
        guard let pull = transitionCoordinator, pull.isInteractive else { return goes() }
        pull.notifyWhenInteractionChanges { if !$0.isCancelled { goes() } }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        way?.left()
    }
}

private struct PanelMarkView: UIViewControllerRepresentable {
    let way: PanelWay
    let leaves: () -> Void

    func makeUIViewController(context: Context) -> PanelMark {
        let mark = PanelMark()
        (mark.way, mark.leaves, mark.view.isUserInteractionEnabled) = (way, leaves, false)
        return mark
    }

    func updateUIViewController(_ mark: PanelMark, context: Context) {}
}

struct GridView: UIViewControllerRepresentable {
    let scan: Scan
    let decisions: Decisions
    let focus: String?
    var onCard: (String) -> GridCell.CardState? = { _ in nil }
    var bars = UIEdgeInsets.zero
    let isCovered: Bool
    let proxy: GridProxy
    @Binding var density: Int
    let start: Whereabouts.Tile?
    var focusLeft: () -> Void
    var act: (Stack, GridAction) -> Void
    var chose: (Stack, Photo, HoldChoice) -> Void

    func makeUIViewController(context: Context) -> GridController {
        let controller = GridController(density: density, start: start)
        proxy.controller = controller
        (controller.flight, proxy.flight.grid) = (proxy.flight, controller)
        return controller
    }

    func updateUIViewController(_ controller: GridController, context: Context) {
        controller.bars = bars
        controller.isCovered = isCovered
        controller.act = act
        controller.chose = chose
        controller.holding = { proxy.isHolding = $0 }
        controller.touched = { scan.isTouched = $0 }
        controller.focusLeft = focusLeft
        controller.densityChanged = { new in Task { @MainActor in density = new } }
        controller.datesChanged = { new in Task { @MainActor in proxy.dates = new } }
        controller.update(stacks: scan.stacks, choice: GridController.Choice(filter: scan.filter, isGrouped: scan.isGrouped), decisions: decisions, focus: focus, onCard: onCard)
    }
}

/// One source: the grid, and under it what becomes of the photos marked in it.
struct GridScreen: View {
    @Environment(LouppeModel.self) private var model
    @Environment(\.dynamicTypeSize) private var textSize
    /// Not “tiles”, whose numbers meant other steps.
    @AppStorage("tile size") private var density = GridController.usualDensity
    @AppStorage(Scan.groupingKey) private var isGrouped = false
    @AppStorage(CardCenter.separateKey) private var isSeparate = true
    @State private var opening: Opening
    @State private var proxy = GridProxy()
    @State private var viewing: Viewing?
    @State private var focus: String?
    /// Unmarked, where the grid showed those before one of the two sets in the bar.
    @State private var before: GridFilter.Mark?
    @State private var showsPanel = false
    /// Counted as the panel opens, and again a moment after the last change: it goes over every photo.
    @State private var cleanup: [FilterPanel.Cleanup] = []
    @State private var showsAlbums = false
    @State private var showsImport = false
    @State private var notice: String?
    /// Asked about before iOS asks, because he may never have looked at an unmarked photo.
    @State private var asked: Removal?
    @State private var bars = UIEdgeInsets.zero
    @State private var width: CGFloat = 0
    /// How many times it has looked for changes in the library, so that an older look does not undo a newer one.
    @State private var follows = 0
    /// What the buttons beside the title take of a bar.
    private static let barButtons: CGFloat = 150

    /// The tile to open at, after iOS had closed the app.
    private let start: Whereabouts.Tile?
    /// Back to where he came from, and to the grid of another card in place of this one.
    private let back: () -> Void
    private let show: (CardSession) -> Void

    init(source: Source, decisions: Decisions, start: Whereabouts.Tile? = nil, back: @escaping () -> Void, show: @escaping (CardSession) -> Void) {
        (self.start, self.back, self.show) = (start, back, show)
        _opening = State(initialValue: Opening(source: source, decisions: decisions))
    }

    private var scan: Scan { opening.scan }
    private var source: Source { scan.source }
    /// The card these photos are on.
    private var session: CardSession? { source.card.flatMap(model.cards.session) }
    private var isOnCard: Bool { source.card != nil }
    private var isAlbum: Bool { if case .album = source.kind { true } else { false } }
    /// It goes over every shot and pick of a card, so each part of the screen asks for it once.
    private var post: CardPost? { session.map { CardPost($0, model: model) } }
    /// What Share takes, which is what the bar counts: the photos marked Yes, of the chosen types.
    private func shared(_ post: CardPost?) -> [String] {
        isOnCard ? post?.shared(of: scan.filter.what == .all ? nil : scan.picks(model.decisions)) ?? [] : scan.picks(model.decisions)
    }
    /// The same for an album, which takes photos of a card once they are in the library.
    private func forAlbum(_ post: CardPost?) -> [String] { post?.left.isEmpty == false ? [] : shared(post) }
    private var canUndo: Bool { !scan.isDeleting && model.decisions.canUndo(in: scan.ids) }
    private var isCovered: Bool { viewing != nil || showsAlbums || showsImport || asked != nil || scan.isDeleting }

    /// An import from this card that ended while its sheet was closed, as soon as nothing lies over the grid.
    private var ending: Importer.Outcome? { isCovered ? nil : session.flatMap { model.cards.importer.untold(of: $0) } }

    private var page: some View {
        grid
        .ignoresSafeArea(.keyboard)
        .navigationTitle(source.title)
        .modifier(TitleLine(title: textSize.isAccessibilitySize ? nil : title, notice: model.telling(notice), width: width - Self.barButtons, proxy: proxy))
        .says($notice)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        // The choice itself is heard from its button. What came of it stands far above.
        .onChange(of: scan.filter) {
            if ![.yes, .no].contains(scan.filter.mark) { before = nil }
            AccessibilityNotification.Announcement(title.wordings[0]).post()
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbar }
        .background { GridKeys(proxy: proxy, isCovered: isCovered, keys: keys) }
    }

    var body: some View {
        page
        // What is deleted is settled, so no mark may change it now.
        .allowsHitTesting(!scan.isDeleting)
        // He may have closed the viewer while iOS still asked about one photo.
        .onChange(of: scan.isDeleting) { if !$1, viewing == nil { deleteDropped() } }
        .alert(asked?.question ?? "", isPresented: Binding { asked != nil } set: { if !$0 { asked = nil } }, presenting: asked) { removal in
            Button("Delete", role: .destructive) { delete(removal) }
            Button("Cancel", role: .cancel) {}
        } message: { Text($0.explanation(inAlbum: isAlbum)) }
        .onChange(of: model.decisions) { scan.take(model.decisions) }
        .onChange(of: isGrouped) { scan.isGrouped = isGrouped }
        .task(id: WaysReading(decisions: model.decisions, filter: scan.filter, photos: scan.photoCount, isRead: scan.isRead, known: scan.canDelete.count, imported: model.cards.importer.imported.count)) {
            guard showsPanel else { return }
            try? await Task.sleep(for: .milliseconds(250))
            if !Task.isCancelled { cleanup = ways }
        }
        // They hold this screen, which holds them, and its photos would stay in memory after he left.
        .onDisappear { cleanup = [] }
        // The bar goes, and the panel with it.
        .onChange(of: source.photos.isEmpty) { if source.photos.isEmpty { showsPanel = false } }
        // A sheet, an import or iOS's question about deleting: the held photo goes back, and nothing is chosen.
        .onChange(of: isCovered) { if isCovered { proxy.controller?.closeHold(.now) } }
        .onChange(of: model.revision) { Task { await follow() } }
        .fullScreenCover(item: $viewing) { start in
            OpenViewer(scan: scan, start: start, flight: proxy.flight) { close(at: $0) }
                .equatable()
                .presentationBackground(.clear)
        }
        .sheet(isPresented: $showsImport) { importSheet }
        .sheet(isPresented: $showsAlbums) { albumSheet }
        .onChange(of: ending, initial: true) {
            guard let ending, let session else { return }
            let words = CardWords.ending(ending, device: UIDevice.current.model)
            notice = ending.arrived == ending.total ? words.title : words.line
            model.cards.importer.told(session)
        }
        .task(id: isGrouped) {
            model.stopReadingAhead()
            guard !isOnCard else { return }
            _ = await opening.assets.value
            scan.isGrouped = isGrouped
            await scan.read()
        }
        .task { if !isOnCard { await scan.readKinds { await opening.assets.value } } }
        .task { if !isOnCard { await scan.learn(PhotoLibrary.canDelete(opening.assets.value)) } }
        // A card is read for grouping once its list is complete, and again when it has come back.
        .task(id: CardReading(state: session?.state, isGrouped: isGrouped)) {
            guard let session, session.state == .open else { return }
            await follow()
            scan.isGrouped = isGrouped
            await scan.read()
        }
        .onChange(of: session?.revision) { Task { await follow() } }
        .modifier(KeepingWhereabouts { whereabouts })
        .onAppear { session?.isShown = true; scan.enter() }
        .onChange(of: session.map { !$0.isFolder && !$0.photos.isEmpty } == true, initial: true) { _, isOnCard in if isOnCard { model.reached(.firstCamera) } }
        .onDisappear {
            guard viewing == nil else { return }
            model.sharing.leave(.grid)
            scan.leave()
            if let session { model.cards.left(session) }
        }
    }

    /// In the viewer, he is at its photo.
    private var whereabouts: Whereabouts? {
        guard !isOnCard else { return nil }
        let viewed = viewing.map { Whereabouts.Tile(photo: $0.viewer.photo.id, date: $0.viewer.photo.date, part: 0.5) }
        return Whereabouts(id: source.id, kind: source.kind, title: source.title, tile: viewed ?? proxy.controller?.whereabouts)
    }

    /// What `ways` goes by.
    private struct WaysReading: Equatable { let decisions: Decisions, filter: GridFilter, photos: Int, isRead: Bool, known: Int, imported: Int }

    private struct CardReading: Equatable { var state: CardSession.State?, isGrouped: Bool }

    /// An import brings every photo marked Yes, so the sheet says which of them the filter hides.
    @ViewBuilder private var importSheet: some View {
        if let session {
            ImportSheet(session: session, shown: scan.filter.isOn ? Set(scan.stacks.flatMap(\.photos).map(\.id)) : nil, cleared: { notice = Decisions.cleared($0) }) { other in
                showsImport = false
                show(other)
            }
        }
    }

    /// The badge of a tile. Asked for the tiles in view alone: a card may hold thousands.
    private var onCard: (String) -> GridCell.CardState? {
        guard isOnCard else { return { _ in nil } }
        let unreadable = CardPictures.shared.unreadable, hasImports = !model.cards.importer.imported.isEmpty
        return { id in unreadable.contains(id) ? .unreadable : hasImports && model.isImported(id) ? .imported : nil }
    }

    /// Photos has changed underneath: photos edited, deleted or new.
    private func follow() async {
        follows += 1
        let mine = follows, now = await model.current(source)
        // The same photos, but what goes with the cover of a burst may be another matter now.
        guard now.photos != source.photos else { return isOnCard ? () : await scan.readCanDelete() }
        let focused = focused, isOther = now.isSeparate != source.isSeparate
        await ImageLoader.shared.prepare(now.photos.map(\.id))
        // A later change was faster.
        guard mine == follows else { return }
        scan.update(now)
        // The tile under the keyboard has another name now.
        if isOther, let focused { DispatchQueue.main.async { focus = proxy.controller?.tile(of: focused.id, near: focused.date) } }
        // A card is read when its list is complete.
        guard !isOnCard else { return }
        let assets = await ImageLoader.shared.look(now.photos.map(\.id))
        await scan.learn(PhotoLibrary.canDelete(assets))
        await scan.readKinds { assets }
        await scan.read()
    }

    /// A card's photos can go into an album once they are in the library.
    private var albumSheet: some View {
        let post = post
        return AlbumSheet(picks: forAlbum(post), suggestedName: post?.days ?? source.title) { words in
            showsAlbums = false
            notice = words
        }
    }

    /// Photos keeps a pair as one item, so only a card has the choice. Tiles do not change under a finger.
    private var pairs: FilterPanel.Pairs? {
        guard let still = session?.pairedWith else { return nil }
        return FilterPanel.Pairs(still: still, isSeparate: Binding { model.cards.isSeparate } set: { new in
            scan.whenAtRest {
                guard new != model.cards.isSeparate else { return }
                isSeparate = new
                model.cards.isSeparate = new
            }
        })
    }

    private var isListing: Bool { session?.state == .listing }

    private var title: GridTitle {
        GridTitle(filter: scan.filter, counts: scan.counts, scenes: scan.stacks.count == scan.photoCount ? nil : scan.stacks.count, grouped: scan.progress, isListing: isListing,
                  toGroup: source.isSeparate ? scan.scenes.count : nil)
    }

    @ViewBuilder private var grid: some View {
        ZStack {
            GridView(scan: scan, decisions: model.decisions, focus: focus, onCard: onCard, bars: bars, isCovered: isCovered, proxy: proxy, density: $density, start: start,
                     focusLeft: { focus = nil }, act: act, chose: chose)
                .modifier(BesideTheBar())
            ZStack {
                if scan.stacks.isEmpty {
                    if let session, source.photos.isEmpty { CardEmpty(session: session, show: show) } else if scan.filter.isOn, !source.photos.isEmpty { FilterEmpty(filter: scan.filter, counts: scan.counts) { scan.filter = GridFilter() } } else { empty }
                }
            }
            .animation(.easeOut(duration: 0.2), value: scan.stacks.isEmpty)
        }
        .overlay(alignment: .bottom) {
            VStack(spacing: 6) {
                // Large text leaves no room for this under the title.
                if textSize.isAccessibilitySize, scan.progress != nil { Text(title.wordings.last!).font(.body).padding(10).glassEffect(.regular, in: .capsule).dynamicTypeSize(.accessibility1) }
            }
            .padding(.bottom, 6)
        }
        .safeAreaBar(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
                if let session, !source.photos.isEmpty { CardBanner(session: session, show: show) }
            }
            // The grid gives way as the line about the card comes.
            .moves(with: session?.isConnected).moves(with: session?.problem)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { bars.top = $0 }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                if let session { ImportButton(session: session) { showsImport = true } }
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
                Button("Show Hidden Pictures") { scan.filter.what = .everything }.buttonStyle(.glass)
            }
        } else {
            ContentUnavailableView("No Photos", systemImage: "photo.on.rectangle")
        }
    }

    static func describe(_ hidden: [PhotoKind: Int]) -> String {
        let parts = [PhotoKind.screenshot, .recording, .receipt, .saved].compactMap { kind -> String? in
            guard let count = hidden[kind], count > 0 else { return nil }
            return switch kind {
            case .screenshot: count == 1 ? "1 screenshot" : "\(count) screenshots"
            case .recording: count == 1 ? "1 screen recording" : "\(count) screen recordings"
            case .receipt: count == 1 ? "1 receipt" : "\(count) receipts"
            default: count == 1 ? "1 saved picture" : "\(count) saved pictures"
            }
        }
        return parts.isEmpty ? "Nothing hidden" : parts.formatted(.list(type: .and)) + " hidden"
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        if !source.photos.isEmpty { bar }
        // Only while there is something to undo: iOS takes a tap on a dimmed button for one on the bar, and scrolls
        // the grid to its start.
        if canUndo {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Undo", systemImage: "arrow.uturn.backward", action: undo).tint(.primary)
            }
        }
    }

    private var bar: some ToolbarContent {
        let rows = cleanup, isOpen = Binding { showsPanel } set: { $0 ? openPanel() : closePanel() }
        return GridBar(counts: scan.counts, filter: scan.filter, actions: actions, isOpen: isOpen, show: show) { panel(rows) }
    }

    private var actions: GridActions {
        let post = post, yes = scan.filter.mark == .yes ? shared(post).count : 0
        let toImport = post.flatMap { $0.left.isEmpty ? nil : $0.open.count }
        return GridActions(toImport: toImport, shared: yes, toAlbum: toImport == nil ? yes : 0,
                           rejects: scan.filter.mark != .no || model.isWaitingForFile ? 0 : scan.countOfNo(model.decisions), isAlbum: isAlbum,
                           onShare: share, onAlbum: { leavePanel { showsAlbums = true } }, onImport: { leavePanel { showsImport = true } }, onDelete: deleteNo)
    }

    /// It stays open while he tries one choice after the other. A tap beside it closes it. It is as high as what it
    /// holds, and scrolls only where the screen has no room for that, from the bottom, where the thumb is.
    private func panel(_ cleanup: [FilterPanel.Cleanup]) -> some View {
        let pull = DragGesture(minimumDistance: 24).onEnded { if $0.translation.height > max(40, 2 * abs($0.translation.width)) { showsPanel = false } }
        return ScrollView {
            FilterPanel(counts: scan.counts, filter: Bindable(scan).filter, isGrouped: $isGrouped, pairs: pairs, isOnCard: isOnCard, isListing: isListing, cleanup: cleanup,
                        hasMarks: scan.filter.mark != nil || !model.decisions.marked(in: scan.ids).isEmpty, show: show)
                .padding(.vertical, 16)
                .contentShape(.rect).simultaneousGesture(pull)
        }
        .defaultScrollAnchor(.bottom)
        .scrollBounceBehavior(.basedOnSize)
        .background(PanelMarkView(way: proxy.panel, leaves: closePanel))
        .frame(idealWidth: 372)
        .presentationCompactAdaptation(.popover)
    }

    private func openPanel() {
        proxy.panel.whenGone {
            cleanup = ways
            showsPanel = true
        }
    }

    private func closePanel() { showsPanel = false }

    /// Nothing can be shown over the panel, so it goes first, and at once: of an animated way out UIKit says only
    /// a second later that it has ended.
    private func leavePanel(_ then: @escaping () -> Void) {
        guard showsPanel, let panel = proxy.controller?.presentedViewController else {
            showsPanel = false
            return proxy.panel.whenGone(then)
        }
        panel.dismiss(animated: false) {
            showsPanel = false
            then()
        }
    }

    /// The ways to clean up, in the panel. Delete No stands in the bar, and here only when it can't be done, to say why.
    private var ways: [FilterPanel.Cleanup] {
        var all: [FilterPanel.Cleanup] = []
        for removal in model.isWaitingForFile ? [] : scan.removals(model.decisions) where removal.what != .no || removal.ids.isEmpty {
            all.append(.init(title: removal.name, detail: removal.detail(inAlbum: isAlbum), role: .destructive, isOn: !removal.isWaiting && !removal.ids.isEmpty) { leavePanel { asked = removal } })
        }
        let marked = model.decisions.marked(in: scan.ids), yes = marked.count { model.decisions[$0] == .yes }
        // Not in red: it takes no photo away, and Undo brings the marks back.
        if !marked.isEmpty { all.append(.init(title: "Clear All Marks", detail: [yes > 0 ? "\(yes) Yes" : nil, marked.count > yes ? "\(marked.count - yes) No" : nil].compactMap(\.self).joined(separator: ", ")) {
            showsPanel = false
            clear()
        }) }
        // Import stands in the bar while something is left to import. After that, this way leads to the other file
        // of a pair and to photos the library no longer shows.
        if let post, !post.picks.isEmpty, post.left.isEmpty { all.append(.init(title: "Import") { leavePanel { showsImport = true } }) }
        return all
    }

    // MARK: Actions

    /// Marks go to the shot the tile shows. Shots behind it stay as they are.
    private func act(_ stack: Stack, _ action: GridAction) {
        let shown = stack.cover(model.decisions).id
        switch action {
        case .open:
            // Gone a moment ago, while its tile still stood in a grid that a finger holds.
            guard scan.stacks.contains(where: { $0.photos.contains { $0.id == shown } }) else { return }
            leavePanel { open(stack, shown) }
        case .yes: mark(shown, .yes)
        case .no: mark(shown, .no)
        case .clear: mark(shown, nil)
        case .delete: leavePanel { delete(stack.cover(model.decisions)) }
        }
    }

    /// The grid hears of it here and not only after the screen was drawn with the mark, or each mark would draw it twice.
    private func mark(_ shown: String, _ decision: Decision?) {
        model.change { $0.mark([shown], decision) }
        scan.take(model.decisions)
    }

    private func open(_ stack: Stack, _ shown: String) {
        focus = focus == nil ? nil : stack.id
        scan.isTouched = true
        // The picture sets off from its tile now, and the viewer is made under it.
        proxy.flight.open(stack.cover(model.decisions), from: stack.id, at: proxy.controller?.handing)
        withoutSlide { viewing = Viewing(viewer: Viewer(scenes: scan.stacks, photo: shown)) }
    }

    /// From the hold menu, about the photo its tile showed as it opened. Marks may have changed since, and with
    /// them the shot that the tile shows: then nothing happens.
    private func chose(_ stack: Stack, _ photo: Photo, _ choice: HoldChoice) {
        guard stack.cover(model.decisions).id == photo.id, scan.source.photos.contains(where: { $0.id == photo.id }) else { return }
        switch choice {
        // As the viewer's buttons: the mark that the photo has is taken away.
        case .yes: act(stack, model.decisions.isWhole(photo.id, .yes) ? .clear : .yes)
        case .no: act(stack, model.decisions.isWhole(photo.id, .no) ? .clear : .no)
        case .delete: leavePanel { delete(photo) }
        }
    }

    /// The viewer's Delete for one photo: it says why a photo has to stay, and otherwise iOS asks.
    private func delete(_ photo: Photo) {
        guard !isOnCard, !scan.isDeleting else { return }
        Task {
            if let why = await Deletion().refusal(of: photo, dropping: false, in: scan) { return notice = why }
            let removal = Removal.of([photo], canDelete: scan.canDelete)
            if let words = await Deletion().run(removal, in: scan, model) { notice = words }
            leaveEmptySet()
        }
    }

    /// The photos with this mark, of the chosen types. A second tap brings back what was shown before, at its place.
    private func show(_ mark: GridFilter.Mark) {
        if scan.filter.mark == mark { return scan.filter.mark = before }
        if scan.filter.mark == .unmarked { before = .unmarked }
        scan.filter.mark = mark
    }

    /// The last photo with the mark that is shown was deleted, or its marks were cleared.
    private func leaveEmptySet() {
        if let mark = scan.filter.mark, mark != .unmarked, scan.counts.marks[mark] == nil { show(mark) }
    }

    private func share() { leavePanel { model.share(shared(post), from: .grid) } }

    private func close(at last: Stack) {
        model.sharing.leave(.viewer)
        guard scan.filter.isOn else {
            // The photo is on its way to its tile before the viewer is taken down, which costs a frame or two.
            proxy.controller?.reveal(last.id, animated: false)
            proxy.flight.land()
            withoutSlide { viewing = nil }
            deleteDropped()
            scan.isTouched = false
            if focus != nil { focus = last.id }
            return
        }
        withoutSlide { viewing = nil }
        deleteDropped()
        // Photos marked in the viewer leave a filter for unmarked ones now, and the last one may be among them.
        scan.take(model.decisions)
        scan.settle()
        scan.isTouched = false
        // After the grid has taken in the change.
        DispatchQueue.main.async {
            defer { proxy.flight.land() }
            guard let controller = proxy.controller, let tile = controller.tile(of: last.id, near: last.date) else { return }
            controller.reveal(tile, animated: false)
            if focus != nil { focus = tile }
        }
    }

    /// The photo flies between its tile and the viewer by itself; the system's slide would cover that.
    private func withoutSlide(_ change: () -> Void) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction, change)
    }

    /// Takes every mark in the open trip or card away, in one step that Undo brings back.
    private func clear() {
        let marked = model.decisions.marked(in: scan.ids)
        model.clear(marked)
        scan.take(model.decisions)
        leaveEmptySet()
        notice = Decisions.cleared(marked.count)
    }

    /// The words under his finger were about these photos.
    private func delete(_ removal: Removal) {
        Task {
            if let words = await Deletion().run(removal, in: scan, model) { notice = words }
            leaveEmptySet()
        }
    }

    private func deleteNo() { if let removal = scan.removals(model.decisions).first(where: { $0.what == .no }) { leavePanel { delete(removal) } } }

    /// iOS asks about everything thrown out in the viewer once that is closed.
    private func deleteDropped() {
        if !scan.dropped.isEmpty { Task {
            if let words = await Deletion().runDropped(in: scan, model) { notice = words }
            leaveEmptySet()
        } }
    }

    private func undo() {
        guard let undone = model.undo(in: scan.ids) else { return }
        scan.take(model.decisions)
        let ids = Set(undone.ids)
        guard let stack = scan.stacks.first(where: { $0.photos.contains { ids.contains($0.id) } }) else {
            notice = undone.text + (undone.ids.count == 1 ? ". The filter hides it." : ". The filter hides them.")
            return
        }
        notice = undone.text
        // After the grid has taken in the change.
        DispatchQueue.main.async { proxy.controller?.point(to: stack.id) }
    }

    // MARK: Keyboard

    private var focused: Stack? { focus.flatMap { id in scan.stacks.first { $0.id == id } } }

    private func open() { focused.map { act($0, .open) } }

    private func move(_ direction: UIKeyboardHIDUsage) { focus = proxy.controller?.neighbour(of: focus, direction) }

    private func toggle(_ decision: Decision) {
        guard let stack = focused else { return }
        act(stack, model.decisions.isWhole(stack.cover(model.decisions).id, decision) ? .clear : decision == .yes ? .yes : .no)
    }

    private var keys: [Key] {
        // Something to share or to put into an album. An import says itself what is left for it. A pick on a card
        // is either left to import or in the library, so one of them is enough to know.
        let hasMarkedYes = isOnCard ? session.map { model.decisions.hasPick(of: $0.shots) } == true : scan.counts.marks[.yes] != nil
        return [
            // Held down, they would mark and clear the same photo in turn.
            Key("Mark Yes", "f", repeats: false, isOn: focus != nil) { toggle(.yes) },
            Key("Mark No", "d", repeats: false, isOn: focus != nil) { toggle(.no) },
            Key("Open", "\r", repeats: false, isOn: focus != nil) { open() },
            Key("Open", " ", repeats: false, isOn: focus != nil) { open() },
            Key("Undo", "z", isOn: canUndo) { undo() },
            Key("Undo", "z", .command, isOn: canUndo) { undo() },
            Key("Share…", "s", .command, repeats: false, isOn: hasMarkedYes) { share() },
            isOnCard ? Key("Import…", "e", .command, repeats: false, isOn: hasMarkedYes) { leavePanel { showsImport = true } }
                : Key("Add to Album…", "e", .command, repeats: false, isOn: hasMarkedYes) { leavePanel { showsAlbums = true } },
            Key("Left", UIKeyCommand.inputLeftArrow) { move(.keyboardLeftArrow) },
            Key("Right", UIKeyCommand.inputRightArrow) { move(.keyboardRightArrow) },
            Key("Up", UIKeyCommand.inputUpArrow) { move(.keyboardUpArrow) },
            Key("Down", UIKeyCommand.inputDownArrow) { move(.keyboardDownArrow) },
            // As a list scrolls on an iPad. Small keyboards have no page keys.
            Key("Page Up", UIKeyCommand.inputPageUp) { move(.keyboardPageUp) },
            Key("Page Down", UIKeyCommand.inputPageDown) { move(.keyboardPageDown) },
            Key("Page Up", UIKeyCommand.inputUpArrow, .alternate) { move(.keyboardPageUp) },
            Key("Page Down", UIKeyCommand.inputDownArrow, .alternate) { move(.keyboardPageDown) },
            Key("First Photo", UIKeyCommand.inputHome) { move(.keyboardHome) },
            Key("Last Photo", UIKeyCommand.inputEnd) { move(.keyboardEnd) },
            Key("First Photo", UIKeyCommand.inputUpArrow, .command) { move(.keyboardHome) },
            Key("Last Photo", UIKeyCommand.inputDownArrow, .command) { move(.keyboardEnd) },
            Key("All", "a", isChosen: !scan.filter.isOn) { scan.filter = GridFilter() },
            Key("Photos", "p", isOn: scan.counts.photos > 0 || scan.filter.what == .photos, isChosen: scan.filter.what == .photos) { if scan.counts.photos > 0 || scan.filter.what == .photos { scan.filter.toggle(.photos) } },
            Key("Videos", "v", isOn: scan.counts.videos > 0 || scan.filter.what == .videos, isChosen: scan.filter.what == .videos) { if scan.counts.videos > 0 || scan.filter.what == .videos { scan.filter.toggle(.videos) } },
            Key("Unmarked", "u", isChosen: scan.filter.mark == .unmarked) { scan.filter.toggle(.unmarked) },
            Key("Marked Yes", "y", isOn: scan.counts.marks[.yes] != nil || scan.filter.mark == .yes, isChosen: scan.filter.mark == .yes) { show(.yes) },
            Key("Marked No", "n", isOn: scan.counts.marks[.no] != nil || scan.filter.mark == .no, isChosen: scan.filter.mark == .no) { show(.no) },
            Key("Group Similar", "g", repeats: false, isChosen: isGrouped) { isGrouped.toggle() },
            Key("Larger Tiles", "+", .command) { proxy.controller?.step(larger: true) },
            Key("Smaller Tiles", "-", .command) { proxy.controller?.step(larger: false) },
            // Held down, the one that closed the viewer would go on and leave the grid.
            Key("Back", UIKeyCommand.inputEscape, repeats: false) { if showsPanel { showsPanel = false } else { back() } },
            Key("Back", "[", .command, repeats: false, action: back),
        ]
    }
}

/// The keys of the grid. While a photo is held they are about that photo, and none reaches the grid behind it.
private struct GridKeys: View {
    let proxy: GridProxy
    let isCovered: Bool
    let keys: [Key]

    var body: some View {
        let grid = proxy.isHolding ? proxy.controller : nil
        KeyCommands(isEnabled: grid != nil || !isCovered, keys: grid.map { grid in [
            Key("Mark Yes", "f", repeats: false) { grid.choose(.yes) },
            Key("Mark No", "d", repeats: false) { grid.choose(.no) },
            Key("Delete", UIKeyCommand.inputDelete, repeats: false) { grid.choose(.delete) },
            Key("Open", "\r", repeats: false) { grid.openHeld() },
            Key("Open", " ", repeats: false) { grid.openHeld() },
            Key("Close", UIKeyCommand.inputEscape, repeats: false) { grid.closeHold() },
        ] } ?? keys)
    }
}

/// The line under the title. It stands apart so that scrolling, which changes the dates in it, does not draw the screen again.
private struct TitleLine: ViewModifier {
    /// Nil where large text leaves no room for it.
    let title: GridTitle?
    let notice: String?
    let width: CGFloat
    let proxy: GridProxy

    func body(content: Content) -> some View {
        let fits = title != nil && notice.map { GridTitle.fits($0, width) } == true
        content
            .navigationSubtitle(fits ? notice! : title?.text(width: width, dates: proxy.dates) ?? "")
            .toolbar { if let notice, !fits { ToolbarItem(placement: .principal) { NoticeText(text: notice).frame(maxWidth: width) } } }
    }
}

/// The grid goes from edge to edge. Where the bar stands at a side of the screen, as on a closed iPhone
/// Duo, it ends beside it: under the bar the circles that mark could not be tapped.
private struct BesideTheBar: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 27.1, *) { Known(content: content) } else { content.ignoresSafeArea() }
    }

    @available(iOS 27.1, *)
    private struct Known: View {
        @Environment(\.toolbarVerticalEdge) private var edge
        let content: Content

        var body: some View {
            content.ignoresSafeArea(edges: edge == nil ? .all : .vertical)
        }
    }
}

/// Stands apart so that the grid is not worked out again with every bit of an import.
private struct ImportButton: View {
    @Environment(LouppeModel.self) private var model
    let session: CardSession
    let open: () -> Void

    var body: some View {
        let progress = model.cards.importer.progress(of: session)
        ZStack {
            if let progress {
                Button(action: open) { ImportLine(progress: progress).padding(.horizontal, 16).padding(.vertical, 10).background(.regularMaterial).pointed(.rect) }.buttonStyle(.plain)
            }
        }
        .moves(with: progress == nil)
    }
}

/// SwiftUI makes the screen anew after every mark and keeps only the state of the first one. So the photos
/// are put in order when the screen is first drawn, and not again for each of the others.
@MainActor private final class Opening {
    private let source: Source, decisions: Decisions
    init(source: Source, decisions: Decisions) { (self.source, self.decisions) = (source, decisions) }

    private(set) lazy var scan = Scan(source: source, decisions: decisions, isGrouped: UserDefaults.standard.bool(forKey: Scan.groupingKey))
    /// What Photos has on them, looked up once for the pictures, the file types and what can be deleted.
    private(set) lazy var assets = Task { [ids = source.photos.map(\.id)] in await ImageLoader.shared.look(ids) }
}

/// Keeps a mark, which changes the grid below, from drawing the viewer once more.
private struct OpenViewer: View, @MainActor Equatable {
    let scan: Scan
    let start: Viewing
    let flight: Flight
    let close: (Stack) -> Void

    static func == (a: Self, b: Self) -> Bool { a.start.id == b.start.id }

    var body: some View { ViewerScreen(scan: scan, viewer: start.viewer, flight: flight, close: close) }
}

/// The open viewer. It is made once, from what the grid showed at the tap: the grid may be empty by the time
/// the screen is drawn again, when the last photo was deleted in Photos.
struct Viewing: Identifiable {
    let id = UUID()
    let viewer: Viewer
}
