import PhotosUI
import SwiftUI

/// What can stand over Home.
enum Page: Hashable { case source(Source), trips, map, albums, folder(String) }

struct HomeScreen: View {
    @Environment(LouppeModel.self) private var model
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.scenePhase) private var phase
    @State private var path: [Page] = []
    /// What was open when iOS closed the app, and the tile that its grid opens at until he leaves it.
    @SceneStorage(Whereabouts.key) private var kept: Data?
    @State private var start: Whereabouts.Tile?
    /// That place was found or given up. From then on a place is only noted for the next start.
    @State private var isBack = false
    /// The small map grows into the large one.
    @Namespace private var room
    @State private var asksForDates = false
    @State private var picksMore = false
    /// By the keyboard or the menu bar. The button has a picker of its own.
    @State private var choosesFolder = false
    @State private var support: SupportSheet?
    /// The width between the margins, which says how many trips and albums stand side by side.
    @State private var width: CGFloat = 0
    @State private var isImporting = false
    /// How far the buttons of an iPad window reach into the page. There is no bar to hold them.
    @State private var windowButtons: CGFloat = 0

    var body: some View {
        @Bindable var model = model
        NavigationStack(path: $path) {
            content
                .accessibilityElement(children: .contain).accessibilityLabel("Louppe")
                .navigationTitle("Louppe")
                // Only the way back has this name. The page itself has no bar.
                .toolbar(.hidden, for: .navigationBar)
                .modifier(TopFade())
                .background {
                    KeyCommands(isEnabled: path.isEmpty && !isBusy, takesKeys: false, keys: [
                        Key("Choose Folder…", "o", .command, repeats: false, isOn: isReady) { FolderChoosing.begin($choosesFolder, in: model) { open($0.source) } },
                    ])
                }
                .modifier(FolderChoosing(isChoosing: $choosesFolder) { open($0.source) })
                .navigationDestination(for: Page.self) { page in
                    Group {
                        switch page {
                        case .source(let source):
                            // Another card in its place gets a screen of its own.
                            GridScreen(source: source, decisions: model.decisions, start: start, back: { if !path.isEmpty { path.removeLast() } }, show: { path = [.source($0.source)] }).id(source.id)
                        case .trips: TripsScreen(room: room, open: { open($0, from: .trips) }) { if path == [.trips] { path.append(.map) } }
                        case .map: TripsMapScreen { open($0, from: .map) }.navigationTransition(.zoom(sourceID: Page.map, in: room))
                        case .albums: AlbumsScreen(folder: nil, open: open) { enter($0, from: .albums) }
                        case .folder(let id): AlbumsScreen(folder: id, open: open) { enter($0, from: .folder(id)) }
                        }
                    }
                    // The grid has keys of its own.
                    .background {
                        if case .source = page {} else {
                            KeyCommands(isEnabled: path.last == page, takesKeys: false, keys: [Key("Back", "[", .command, repeats: false) { back(from: page) }])
                            Button("Back") { back(from: page) }.keyboardShortcut(.cancelAction).disabled(path.last != page).opacity(0).accessibilityHidden(true)
                        }
                    }
                }
        }
        .sheet(isPresented: $asksForDates) { DatesSheet { path.append(.source($0)) } }
        .sheet(isPresented: $picksMore) { LimitedPicker().ignoresSafeArea() }
        .modifier(SupportHosting(sheet: $support, isHome: isHome, isElsewhere: !path.isEmpty || asksForDates || picksMore || choosesFolder))
        .task(id: [model.isLoaded, model.isWhole]) { await goBack() }
        .onChange(of: path) {
            if case .source = path.last { return }
            (kept, start) = (nil, nil)
        }
        .onChange(of: phase) { _, new in if new == .active { Task { await model.cameBack() } } }
        .alert("Louppe", isPresented: Binding(get: { model.problem != nil }, set: { if !$0 { model.problem = nil } })) { } message: { Text(model.problem ?? "") }
    }

    @ViewBuilder private var content: some View {
        switch model.access {
        case .unknown:
            ContentUnavailableView {
                Label("Choose from Your Photos", systemImage: "photo.stack")
            } description: {
                Text("Photos stay on this device. Louppe never edits them, and deletes only what you tell it to.").foregroundStyle(Color.quiet)
            } actions: {
                Button("Continue") { Task { await model.askForAccess() } }.buttonStyle(.glassProminent).tint(.louppeFilledAccent)
            }
        case .denied:
            ContentUnavailableView {
                Label("No Access to Photos", systemImage: "lock")
            } description: {
                Text("Allow access in Settings to choose from your photos.").foregroundStyle(Color.quiet)
            } actions: { SettingsButton() }
        case .limited, .full:
            ZStack { if !isHome { ProgressView() } else { library } }.animation(.easeOut(duration: 0.2), value: isHome)
        }
    }

    /// What decides how tall the parts of the page are. When one comes or goes, those below it glide.
    private struct Parts: Equatable { var cards: [String], isCut: Bool, isImporting: Bool, hasAlbums: Bool, types: Int, trips: [String] }
    private var parts: Parts {
        Parts(cards: model.cards.sessions.map(\.id), isCut: model.cards.importer.interrupted != nil, isImporting: isImporting,
              hasAlbums: model.shelves != nil, types: model.mediaTypes.count, trips: model.trips.prefix(8).map(\.id))
    }

    private var library: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                CardsSection { open($0.source) }
                if model.access == .limited { limited }
                if model.photos.isEmpty {
                    ContentUnavailableView("No Photos", systemImage: "photo.on.rectangle")
                } else {
                    section(Text("Dates").font(.title2.bold())) { DatesRow(open: open, choose: { asksForDates = true }) }
                    if !model.trips.isEmpty { section(heading("Trips", .trips)) { trips } }
                    if model.shelves?.isEmpty != true { section(heading("Albums", .albums)) { albums } }
                    if !model.mediaTypes.isEmpty { section(Text("Media Types").font(.title2.bold())) { MediaTypes(columns: HomeCount.columns(in: width, atLeast: textSize.isAccessibilitySize ? 280 : 160, spacing: 8), open: open) } }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .moves(with: parts)
            .background { ImportWatch(isUnderway: $isImporting) }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            Button("Support Louppe") { support = .tips(isAnswer: false) }
                .buttonStyle(HomeButton(color: .quiet)).padding(.bottom, 12)
        }
        .contentMargins(.top, windowButtons, for: .scrollContent)
        .onGeometryChange(for: CGFloat.self) { max(0, $0.containerCornerInsets.topLeading.height) } action: { windowButtons = $0 }
    }

    /// Home stays away until then, or the grid would take its place under a finger.
    private var isReturning: Bool { !isBack && kept != nil && Whereabouts.isKept }
    private var isHome: Bool { model.isLoaded && !isReturning }

    /// Back to the grid that was open when iOS closed the app, before Home is shown. With a card connected he may
    /// have come for that, and without access he starts anew.
    private func goBack() async {
        guard model.access == .full || model.access == .limited else { return kept = nil }
        guard model.isLoaded, !isBack else { return }
        guard Whereabouts.isKept, model.cards.sessions.isEmpty, let was = kept.flatMap({ try? JSONDecoder().decode(Whereabouts.self, from: $0) }) else { return (kept, isBack) = (nil, true) }
        let source = await model.find(was)
        // It may be further back than the newest photos, which come first.
        guard !isBack, source != nil || model.isWhole else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            (kept, isBack) = (nil, true)
            if let source, path.isEmpty { (start, path) = (was.tile, [.source(source)]) }
        }
    }

    /// Two quick taps open one grid, not two. A large album takes a moment to open. By then he may be
    /// somewhere else, and stays there.
    private func open(_ source: Source) {
        if path.isEmpty, !isBusy { path.append(.source(source)) }
    }

    private var isBusy: Bool { asksForDates || picksMore || choosesFolder || support != nil }
    private var isReady: Bool { isHome && (model.access == .full || model.access == .limited) }

    private func back(from page: Page) { if path.last == page { path.removeLast() } }

    private func open(_ source: Source, from page: Page) {
        if path.last == page { path.append(.source(source)) }
    }

    private func enter(_ folder: String, from page: Page) {
        if path.last == page { path.append(.folder(folder)) }
    }

    /// Leads to a screen of its own, as the headings in Photos do. The whole line takes the tap, up to the margins.
    private func heading(_ title: String, _ page: Page) -> some View {
        NavigationLink(value: page) {
            HStack(spacing: 6) {
                Text(title).font(.title2.bold())
                Image(systemName: "chevron.forward").font(.subheadline.bold()).foregroundStyle(Color.quiet)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(.rect)
            .pointed(.rect(cornerRadius: 10, style: .continuous))
        }
        // As high as a finger needs, without moving what is around it.
        .padding(.vertical, -8)
        .buttonStyle(.plain)
        .reached { if path.isEmpty { path.append(page) } }
        .accessibilityLabel(title).accessibilityIdentifier("all \(title)")
    }

    private func section(_ title: some View, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            title.accessibilityAddTraits(.isHeader)
            content()
        }
    }

    @ViewBuilder private var trips: some View {
        let columns = HomeCount.columns(in: width, atLeast: 320, spacing: 20), few = HomeCount.trips(of: model.trips.count, columns: columns)
        TripRows(trips: Array(model.trips.prefix(few)), columns: columns, open: open)
    }

    @ViewBuilder private var albums: some View {
        let columns = HomeCount.columns(in: width, atLeast: AlbumsGrid.least(textSize), spacing: 12), few = HomeCount.albums(of: model.recentAlbums.count, columns: columns)
        if model.shelves == nil, model.recentAlbums.isEmpty { ProgressView().frame(maxWidth: .infinity, minHeight: 200) } else {
            AlbumsGrid(columns: columns, shelves: [PhotoLibrary.Shelf(id: "recent", title: "", entries: model.recentAlbums.prefix(few).map { .album($0) })], open: open)
        }
    }

    private var limited: some View {
        HStack(alignment: .firstTextBaseline) {
            let videos = model.photos.count(where: \.isVideo)
            Text("Louppe can see \(CardWords.count(model.photos.count - videos, videos))")
            Spacer()
            Button("Choose More") { picksMore = true }.buttonStyle(.glass)
        }
    }
}

/// Stands apart, so that Home is not drawn again with every bit of an import.
private struct ImportWatch: View {
    @Environment(LouppeModel.self) private var model
    @Binding var isUnderway: Bool
    var body: some View { Color.clear.onChange(of: model.cards.importer.progress != nil, initial: true) { isUnderway = $1 } }
}

private struct DatesSheet: View {
    @Environment(LouppeModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let open: (Source) -> Void
    @State private var start = Date()
    @State private var end = Date()

    private var source: Source { model.source(from: start, to: end) }
    /// Older photos may still be on their way.
    private var isKnown: Bool { model.knows(since: min(start, end)) }

    var body: some View {
        NavigationStack {
            Form {
                DatePicker("From", selection: $start, displayedComponents: .date)
                DatePicker("To", selection: $end, displayedComponents: .date)
                LabeledContent("Photos and Videos", value: isKnown ? "\(source.photos.count)" : "…")
            }
            .navigationTitle("Dates").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", systemImage: "xmark") { dismiss() }.keyboardShortcut(.cancelAction) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Open") { let chosen = source; dismiss(); open(chosen) }.disabled(!isKnown || source.photos.isEmpty).keyboardShortcut(.defaultAction)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .onAppear {
            guard let last = model.photos.last?.date else { return }
            end = last
            start = Calendar.current.date(byAdding: .day, value: -6, to: last) ?? last
        }
    }
}

/// iOS's own sheet for changing which photos the app may see.
private struct LimitedPicker: UIViewControllerRepresentable {
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> Host { Host { dismiss() } }
    func updateUIViewController(_ controller: Host, context: Context) {}

    final class Host: UIViewController {
        private let done: () -> Void
        private var isPresented = false
        init(done: @escaping () -> Void) { self.done = done; super.init(nibName: nil, bundle: nil) }
        required init?(coder: NSCoder) { fatalError() }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            guard !isPresented else { return }
            isPresented = true
            PHPhotoLibrary.shared().presentLimitedLibraryPicker(from: self) { _ in Task { @MainActor in self.done() } }
        }
    }
}
