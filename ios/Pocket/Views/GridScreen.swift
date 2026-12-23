import SwiftUI

/// Lets SwiftUI ask the grid where things are.
@MainActor final class GridProxy { weak var controller: GridController? }

struct GridView: UIViewControllerRepresentable {
    let scan: Scan
    let decisions: Decisions
    let focus: String?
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
        controller.update(days: scan.days, decisions: decisions, focus: focus)
    }
}

/// One source: the grid, and the post growing under or beside it.
struct GridScreen: View {
    @Environment(PocketModel.self) private var model
    @Environment(\.horizontalSizeClass) private var widthClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("density") private var density = 2
    @State private var scan: Scan
    @State private var proxy = GridProxy()
    @State private var holding: GridController.Holding?
    @State private var viewing: Viewing?
    @State private var focus: String?
    @State private var showsPost = false
    @State private var showsAlbums = false

    let source: Source

    init(source: Source, picks: Set<String>) {
        self.source = source
        _scan = State(initialValue: Scan(source: source, picks: picks))
    }

    private var picks: [String] { model.picks(in: source) }
    private var isWide: Bool { widthClass == .regular }
    private var isCovered: Bool { viewing != nil || showsPost || showsAlbums }

    var body: some View {
        HStack(spacing: 0) {
            grid
            if isWide {
                Divider().ignoresSafeArea()
                PostPanel(picks: picks, source: source, addToAlbum: { showsAlbums = true })
                    .frame(width: 300)
            }
        }
        .navigationTitle(source.title)
        .navigationSubtitle(subtitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbar }
        .background { keys }
        .overlay { if let holding { HoldOverlay(holding: holding, decisions: model.decisions).transition(.opacity) } }
        .fullScreenCover(item: $viewing) { start in
            ViewerScreen(scenes: start.scenes, scene: start.scene) { last in
                close(at: last)
            }
            .presentationBackground(.clear)
        }
        .sheet(isPresented: $showsPost) {
            NavigationStack {
                PostPanel(picks: picks, source: source, addToAlbum: { showsAlbums = true })
                    .navigationTitle("Post").navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { showsPost = false } } }
                    .sheet(isPresented: Binding(get: { showsAlbums && showsPost }, set: { showsAlbums = $0 })) { albumSheet }
            }
        }
        .sheet(isPresented: Binding(get: { showsAlbums && !showsPost }, set: { showsAlbums = $0 })) { albumSheet }
        .task {
            model.stopReadingAhead()
            await ImageLoader.shared.prepare(source.photos.map(\.id))
            await scan.read()
        }
    }

    private var albumSheet: some View { AlbumSheet(picks: picks, suggestedName: source.title) }

    private var subtitle: String {
        if let progress = scan.progress { return "Grouping \(progress) of \(source.photos.count)" }
        let photos = scan.filtered.shown.count
        let text = photos == 1 ? "1 photo" : "\(photos) photos"
        return scan.stackCount == photos ? text : "\(text) in \(scan.stackCount) scenes"
    }

    @ViewBuilder private var grid: some View {
        ZStack {
            GridView(scan: scan, decisions: model.decisions, focus: focus, proxy: proxy, density: $density,
                     hold: { new in withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) { holding = new } },
                     act: act, decide: { photo, decision in model.change { $0.mark([photo.id], decision) } })
                .ignoresSafeArea()
            if scan.days.isEmpty { empty }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !isWide && !source.photos.isEmpty {
                Tray(picks: picks, canUndo: model.decisions.canUndo, undo: undo) { showsPost = true }
            }
        }
    }

    @ViewBuilder private var empty: some View {
        if scan.filtered.hiddenCount > 0 {
            ContentUnavailableView {
                Label("No Camera Photos", systemImage: "camera")
            } description: {
                Text(Self.describe(scan.filtered.hidden))
            } actions: {
                Button("Show Everything") { scan.show = .everything }.buttonStyle(.glass)
            }
        } else {
            ContentUnavailableView("No Photos", systemImage: "photo.on.rectangle", description: Text("Nothing was taken on these days."))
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
                Button("Undo", systemImage: "arrow.uturn.backward", action: undo).disabled(!model.decisions.canUndo)
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Menu("Show", systemImage: "line.3.horizontal.decrease") {
                Section(scan.show == .cameraOnly ? Self.describe(scan.filtered.hidden) : "") {
                    Picker("Show", selection: Bindable(scan).show) {
                        Label("Camera Photos", systemImage: "camera").tag(Show.cameraOnly)
                        Label("Everything", systemImage: "photo.on.rectangle").tag(Show.everything)
                    }
                    .pickerStyle(.inline).labelsHidden()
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

    // MARK: Actions

    private func act(_ stack: Stack, _ action: GridAction) {
        let ids = stack.photos.map(\.id)
        switch action {
        case .open:
            focus = focus == nil ? nil : stack.id
            let scenes = scan.days.flatMap(\.stacks)
            withoutSlide { viewing = Viewing(scenes: scenes, scene: scenes.firstIndex { $0.id == stack.id } ?? 0) }
        case .yes: model.change { $0.mark([stack.cover($0).id], .yes) }
        case .no: model.change { $0.mark(ids, .no) }
        case .clear: model.change { $0.mark(ids, nil) }
        }
    }

    private func close(at last: Stack) {
        withoutSlide { viewing = nil }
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
        var touched: [String] = []
        model.change { touched = $0.undo() }
        guard let id = touched.first,
              let stack = scan.days.lazy.flatMap(\.stacks).first(where: { $0.photos.contains { $0.id == id } }) else { return }
        proxy.controller?.reveal(stack.id, animated: true)
    }

    // MARK: Keyboard

    private var focused: Stack? { focus.flatMap { id in scan.days.lazy.flatMap(\.stacks).first { $0.id == id } } }

    private func move(_ direction: UIKeyboardHIDUsage) { focus = proxy.controller?.neighbour(of: focus, direction) }

    private func toggle(_ decision: Decision) {
        guard let stack = focused else { return }
        act(stack, stack.decision(model.decisions) == decision ? .clear : decision == .yes ? .yes : .no)
    }

    private var keys: some View {
        KeyCommands(isEnabled: !isCovered) {
            Button("Yes") { toggle(.yes) }.keyboardShortcut("f", modifiers: [])
            Button("No") { toggle(.no) }.keyboardShortcut("d", modifiers: [])
            Button("Open") { focused.map { act($0, .open) } }.keyboardShortcut(.space, modifiers: [])
            Button("Undo") { undo() }.keyboardShortcut("z", modifiers: [])
            Button("Undo") { undo() }.keyboardShortcut("z")
            Button("Left") { move(.keyboardLeftArrow) }.keyboardShortcut(.leftArrow, modifiers: [])
            Button("Right") { move(.keyboardRightArrow) }.keyboardShortcut(.rightArrow, modifiers: [])
            Button("Up") { move(.keyboardUpArrow) }.keyboardShortcut(.upArrow, modifiers: [])
            Button("Down") { move(.keyboardDownArrow) }.keyboardShortcut(.downArrow, modifiers: [])
            Button("Larger Tiles") { proxy.controller?.setDensity(density - 1) }.keyboardShortcut("+")
            Button("Smaller Tiles") { proxy.controller?.setDensity(density + 1) }.keyboardShortcut("-")
        }
    }
}

struct Viewing: Identifiable {
    let id = UUID()
    let scenes: [Stack]
    let scene: Int
}

/// Keyboard shortcuts without visible buttons. They work whatever has the focus, and a held
/// Command key lists them.
struct KeyCommands<Content: View>: View {
    let isEnabled: Bool
    @ViewBuilder let content: Content

    var body: some View {
        if isEnabled {
            VStack { content }
                .frame(width: 0, height: 0)
                .opacity(0)
                .accessibilityHidden(true)
        }
    }
}
