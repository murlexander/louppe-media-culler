import PhotosUI
import SwiftUI

/// What can stand over Home.
enum Page: Hashable { case source(Source), calendar, trips, map, albums, folder(String), waiting(Wanted) }

/// What he tapped on Home before Photos had been read: a trip as it stood there last time, or the last days.
/// Its page waits for the photos and becomes their grid.
enum Wanted: Hashable { case trip(HomeMemory.Trip), days(Int, Date) }

/// The parts of Home whose length Photos decides.
enum HomePart: Hashable { case trips, albums, types }

struct HomeScreen: View {
    @Environment(LouppeModel.self) private var model
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var path: [Page] = []
    /// What was open when iOS closed the app, and the tile that its grid opens at until he leaves it.
    @SceneStorage(Whereabouts.key) private var kept: Data?
    @State private var start: Whereabouts.Tile?
    /// That place was found or given up. From then on a place is only noted for the next start.
    @State private var isBack = false
    /// The small map grows into the large one.
    @Namespace private var room
    @State private var asksForDates = false
    /// Several days are being chosen on the calendar.
    @State private var choosesDays = false
    @State private var picksMore = false
    /// By the keyboard or the menu bar. The button has a picker of its own.
    @State private var choosesFolder = false
    @State private var support: SupportSheet?
    @State private var isImporting = false
    /// How far the buttons of an iPad window reach into the page. There is no bar to hold them.
    @State private var windowButtons: CGFloat = 0
    /// A grid has just taken the place of another page. A finger on its way there must not mark a photo.
    @State private var isArriving = false
    /// Everything on Home is what Photos says. What is corrected before that is corrected without a glide.
    @State private var isSettled = false
    /// Trips or albums have just changed places, and a tap may be meant for what stood there.
    @State private var isMoving = false
    @State private var moved = ContinuousClock.now
    /// How many trips, albums and media types the page was laid out for when it first stood: those of last time, or
    /// the usual number. Each part keeps that room until Photos has said what it holds and he can't see it change,
    /// so that nothing moves under his eyes while the library is read. Nil until the page stands.
    @State private var held: [HomePart: Int]?
    /// The parts that begin below the window, or show no more than their heading.
    @State private var below: Set<HomePart> = []
    /// A grid has covered Home for longer than it takes to slide in.
    @State private var isCovered = false

    var body: some View {
        @Bindable var model = model
        LaunchLog.mark(.body)
        return NavigationStack(path: $path) {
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
                        // Not read yet is not none.
                        case .trips: if model.isLoaded { TripsScreen(room: room, open: { open($0, from: .trips) }) { if path == [.trips] { path.append(.map) } } } else { Pause(title: "Trips") }
                        case .calendar: if model.isLoaded { CalendarScreen(isChoosing: $choosesDays) { open($0, from: .calendar) } } else { Pause(title: "Calendar") }
                        case .map: TripsMapScreen { open($0, from: .map) }.navigationTransition(.zoom(sourceID: Page.map, in: room))
                        case .albums: AlbumsScreen(folder: nil, open: open) { enter($0, from: .albums) }
                        case .folder(let id): AlbumsScreen(folder: id, open: open) { enter($0, from: .folder(id)) }
                        case .waiting(let wanted): Pause(title: title(of: wanted)).task(id: [model.isLoaded, model.isWhole]) { find(wanted, on: page) }
                        }
                    }
                    .allowsHitTesting(!isArriving)
                    // The grid has keys of its own.
                    .background {
                        if case .source = page {} else {
                            KeyCommands(isEnabled: path.last == page, takesKeys: false, keys: [Key("Back", "[", .command, repeats: false) { back(from: page) }])
                            Button("Back") { if choosesDays { choosesDays = false } else { back(from: page) } }.keyboardShortcut(.cancelAction).disabled(path.last != page).opacity(0).accessibilityHidden(true)
                        }
                    }
                }
        }
        // For every page. A sheet doesn't take it over and has its own. iOS 27 would end the fade at a straight line.
        .scrollEdgeEffectStyle(.soft, for: .top)
        // A second tap while the sheet leaves opens nothing more.
        .sheet(isPresented: $asksForDates) { DatesSheet { if path.isEmpty { path.append(.source($0)) } } }
        .sheet(isPresented: $picksMore) { LimitedPicker().ignoresSafeArea() }
        // No letter over a Home that is still last time's.
        .modifier(SupportHosting(sheet: $support, isHome: isHome && model.isLoaded, isElsewhere: !path.isEmpty || asksForDates || picksMore || choosesFolder))
        .task(id: [model.isLoaded, model.isWhole]) { await goBack() }
        .task(id: path.isEmpty) {
            if path.isEmpty { isCovered = false } else if (try? await Task.sleep(for: .milliseconds(600))) != nil { isCovered = true }
        }
        .onChange(of: path) {
            // He went somewhere himself, so nothing takes him back.
            if !path.isEmpty { isBack = true }
            if case .source = path.last { return }
            (kept, start) = (nil, nil)
        }
        .onChange(of: phase) { _, new in
            if new == .active { Task { await model.cameBack() } } else {
                model.remember()
                // What he waited for should not open while he is away.
                if case .waiting = path.last { path.removeLast() }
            }
        }
        // Without access there is nothing to stand over the page that says so.
        .onChange(of: model.access) { _, new in if new == .denied || new == .unknown { path = [] } }
        .onChange(of: model.isWhole && model.shelves != nil && model.remembered == nil, initial: true) { isSettled = $1 }
        .onChange(of: places) { old, _ in
            guard !old.isEmpty else { return }
            (isMoving, moved) = (true, .now)
            Task {
                try? await Task.sleep(for: .milliseconds(350))
                // A later move has its own wait.
                if moved.duration(to: .now) >= .milliseconds(340) { isMoving = false }
            }
        }
        .alert("Louppe", isPresented: Binding(get: { model.problem != nil }, set: { if !$0 { model.problem = nil } })) { } message: { Text(model.problem ?? "") }
    }

    @ViewBuilder private var content: some View {
        switch model.access {
        // Started before the first unlock, the app does not know yet.
        case .unknown where model.opening == nil: Color.clear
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
            // Home stands from the first frame. Only while the grid that was open may still take its place, a still
            // page stands here, or a tap meant for Home would land on a photo.
            ZStack { if let place = returning { Pause(title: place.title, isRoot: true) } else { library } }.animation(.easeOut(duration: 0.2), value: isHome)
        }
    }

    /// What decides how tall the parts of the page are. When one comes or goes, those below it glide.
    private struct Parts: Equatable { var cards: [String], isCut: Bool, isImporting: Bool }
    private var parts: Parts { Parts(cards: model.cards.sessions.map(\.id), isCut: model.cards.importer.interrupted != nil, isImporting: isImporting) }
    /// The same for what comes from Photos.
    private struct Lists: Equatable { var hasAlbums: Bool, types: Int, trips: [String] }
    private var lists: Lists { Lists(hasAlbums: model.shelves != nil, types: model.mediaTypes.count, trips: model.homeTrips.map(\.id)) }
    /// What stands where among the trips, albums and media types.
    private var places: [String] { model.homeTrips.map(\.id) + model.recentAlbums.prefix(12).map(\.id) + model.mediaTypes.map(\.id) }
    /// How many of each part the first frame shows or leaves room for, as long as Photos has not said: those of
    /// last time, else as many as last time when only the words are out of date, else the usual page. With
    /// selected photos nothing is kept, and the parts come when all of them are known. One more than Home shows
    /// stands for all the others, and for the line that leads to them.
    private var first: [HomePart: Int] {
        guard model.access == .full else { return [:] }
        let memory = model.remembered, shape = HomeMemory.shape
        var places: [HomePart: Int] = [:]
        if !model.isLoaded { places[.trips] = memory?.tripRoom ?? shape?.trips ?? HomeCount.mostTrips + 1 }
        else if !knowsTrips { places[.trips] = model.homeTrips.count + 1 }
        if model.shelves == nil {
            if memory != nil || model.recentAlbums.isEmpty { places[.albums] = memory?.albumRoom ?? shape?.albums ?? HomeCount.mostAlbums + 1 }
            if memory != nil || model.mediaTypes.isEmpty { places[.types] = memory?.types.count ?? shape?.types ?? HomeCount.usualTypes }
        }
        // Where nothing stood, nothing is held back.
        return places.filter { $0.value > 0 }
    }

    private func room(_ part: HomePart) -> Int? { (held ?? first)[part] }

    /// Photos has said how many trips there are, or at least that there are more than Home ever shows.
    private var knowsTrips: Bool { model.isWhole || model.isLoaded && model.trips.count > HomeCount.mostTrips }

    /// Everything is known, and each part after this one is empty or begins below the window. When this one takes the
    /// size it needs, only a gap closes before his eyes.
    private func isLastInView(_ part: HomePart) -> Bool {
        guard model.isWhole, model.shelves != nil else { return false }
        let all: [(HomePart, Bool)] = [(.trips, model.homeTrips.isEmpty), (.albums, model.recentAlbums.isEmpty), (.types, model.mediaTypes.isEmpty)]
        return all.drop { $0.0 != part }.dropFirst().allSatisfy { $0.1 || below.contains($0.0) }
    }

    /// He is not looking at Home.
    private var isAway: Bool { isCovered || phase == .background }

    /// A part lets go of its room once Photos has said what it holds, and either the room is right as it is, or he
    /// can't see it change: a grid covers Home, the app is in the background, or the part begins below the window. With
    /// few trips or albums the page would stay half blank, so the last part in view lets go as well.
    private func keeps(_ part: HomePart, isKnown: Bool, isSame: Bool, _ view: some View) -> some View {
        view
            .onGeometryChange(for: Bool.self) { $0.bounds(of: .scrollView).map { $0.maxY <= 44 } ?? false } action: { if $0 { below.insert(part) } else { below.remove(part) } }
            .onChange(of: isKnown && (isSame || isAway || below.contains(part) || isLastInView(part)), initial: true) { _, isFree in if isFree { held?[part] = nil } }
    }

    private var library: some View {
        // Measured before anything is drawn, or the first frame would have one column.
        GeometryReader { space in
            let width = max(0, space.size.width - 32)
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    CardsSection { open($0.source) }
                    if model.access == .limited { limited }
                    if model.isWhole, model.photos.isEmpty {
                        ContentUnavailableView("No Photos", systemImage: "photo.on.rectangle")
                    } else {
                        Group {
                            section(heading("Dates", .calendar)) { DatesRow(open: open, choose: { if path.isEmpty, !isBusy { asksForDates = true } }) { path.append(.source($0)) } }
                            // With selected photos nothing says how many there will be, so they come together.
                            if model.access == .full || model.isWhole && model.shelves != nil {
                                trips(in: width)
                                albums(in: width)
                                types(in: width)
                            } else { Wheel() }
                        }
                        .allowsHitTesting(!isMoving)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .moves(with: parts)
                .animation(isSettled && !reduceMotion ? .snappy(duration: 0.25) : nil, value: lists)
                .background { ImportWatch(isUnderway: $isImporting) }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                Button("About and Support") { support = .about(isAnswer: false) }
                    // At the largest text one line of it is wider than a small iPhone, and would make the whole page wider.
                    .buttonStyle(HomeButton(color: .quiet, wraps: true)).multilineTextAlignment(.center).padding(.horizontal, 16).padding(.bottom, 12)
            }
            .contentMargins(.top, windowButtons, for: .scrollContent)
            .onGeometryChange(for: CGFloat.self) { max(0, $0.containerCornerInsets.topLeading.height) } action: { windowButtons = $0 }
        }
        .task { if held == nil { held = first } }
        // Another access empties the lists, and the page is laid out anew.
        .onChange(of: model.access) { held = first }
    }

    /// What was open when iOS closed the app, while it is still being looked for.
    private var returning: Whereabouts? {
        guard !isBack, Whereabouts.isKept else { return nil }
        return kept.flatMap { try? JSONDecoder().decode(Whereabouts.self, from: $0) }
    }
    private var isHome: Bool { returning == nil }

    /// Back to the grid that was open when iOS closed the app, before Home is shown. With a card connected he may
    /// have come for that, and without access he starts anew.
    private func goBack() async {
        guard model.opening != nil else { return }
        guard model.access == .full || model.access == .limited else { return kept = nil }
        guard model.isLoaded, !isBack else { return }
        // A card that was plugged in before the start is named a moment after it, and then he came for the card.
        await model.cards.looked()
        guard !isBack else { return }
        guard Whereabouts.isKept, model.cards.sessions.isEmpty, let was = kept.flatMap({ try? JSONDecoder().decode(Whereabouts.self, from: $0) }) else { return (kept, isBack) = (nil, true) }
        let source = await model.find(was)
        // It may be further back than the newest photos, which come first.
        guard !isBack, source != nil || model.isWhole else { return }
        if let source, path.isEmpty { arrive(at: source, was.tile) }
        (kept, isBack) = (nil, true)
    }

    /// Puts a grid where another page stood, at once. For 350 ms it takes no touch.
    private func arrive(at source: Source, _ tile: Whereabouts.Tile? = nil, inPlaceOf page: Page? = nil) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            isArriving = true
            if page == nil { (start, path, isBack) = (tile, [.source(source)], true) } else { path[path.count - 1] = .source(source) }
        }
        Task {
            try? await Task.sleep(for: .milliseconds(350))
            isArriving = false
        }
    }

    /// The page that waits becomes the grid of what he tapped, if Photos has it, and leads back to Home if not.
    /// Only while it is the page in front.
    private func find(_ wanted: Wanted, on page: Page) {
        guard model.isLoaded, path.last == page else { return }
        switch wanted {
        case .trip(let trip):
            if let now = model.trip(trip) { arrive(at: now, inPlaceOf: page) } else if model.isWhole { path.removeLast() }
        case .days(let days, let now):
            if model.hasPhotos(inLast: days, now: now) { arrive(at: model.source(ofLast: days, now: now), inPlaceOf: page) } else { path.removeLast() }
        }
    }

    private func title(of wanted: Wanted) -> String {
        switch wanted {
        case .trip(let trip): trip.title
        case .days(let days, let now): model.title(ofLast: days, now: now)
        }
    }

    /// Two quick taps open one grid, not two. A large album takes a moment to open. By then he may be
    /// somewhere else, and stays there.
    private func open(_ source: Source) {
        // An album that came back without photos is gone from Photos, and leaves Home as the library is read.
        if case .album = source.kind, source.photos.isEmpty { return }
        if path.isEmpty, !isBusy { path.append(.source(source)) }
    }

    /// A trip on Home may be one of last time. The grid is that of the trip Photos has now, and until Photos has
    /// been read, a page waits for it.
    private func open(_ trip: HomeMemory.Trip) {
        guard path.isEmpty, !isBusy else { return }
        if !model.isLoaded { path.append(.waiting(.trip(trip))) } else if let now = model.trip(trip) { path.append(.source(now)) }
    }

    private func open(last days: Int, from now: Date) {
        guard path.isEmpty, !isBusy else { return }
        path.append(model.isLoaded ? .source(model.source(ofLast: days, now: now)) : .waiting(.days(days, now)))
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

    /// The same way under what Home shows. Where that is not known to be only a part, the line is empty.
    private func seeAll(_ title: String, _ page: Page, isOn: Bool) -> some View {
        NavigationLink(value: page) {
            Text("See All").font(.subheadline).foregroundStyle(Color.louppeAccent)
                .padding(.horizontal, 14).frame(minHeight: 44)
                .contentShape(.rect)
                .pointed(.capsule, isOn: isOn)
        }
        .buttonStyle(.plain).disabled(!isOn)
        .reached(isOn: isOn) { if path.isEmpty { path.append(page) } }
        .accessibilityLabel("See All \(title)")
        .modifier(Room(isEmpty: !isOn))
        .frame(maxWidth: .infinity)
        .padding(.vertical, -8)
    }

    private func section(_ title: some View, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            title.accessibilityAddTraits(.isHeader)
            content()
        }
    }

    @ViewBuilder private func trips(in width: CGFloat) -> some View {
        let columns = HomeCount.columns(in: width, atLeast: 320, spacing: 20), all = model.homeTrips, most = HomeCount.trips(of: all.count, columns: columns)
        let total = knowsTrips ? model.trips.count : all.count + (model.remembered?.hasMoreTrips == true ? 1 : 0)
        let room = room(.trips), rows = room.map { HomeCount.rows(HomeCount.trips(of: $0, columns: columns), columns) }
        let hasLine = room.map { $0 > HomeCount.trips(of: $0, columns: columns) } ?? (total > most)
        let shown = Array(all.prefix(rows.map { min(most, $0 * columns) } ?? most)), isKnown = model.isLoaded
        if rows != nil || !shown.isEmpty {
            keeps(.trips, isKnown: knowsTrips, isSame: rows == HomeCount.rows(most, columns) && hasLine == (total > most), section(heading("Trips", .trips)) {
                TripRows(trips: shown, columns: columns, awaited: isKnown || !all.isEmpty ? 0 : HomeCount.trips(of: room ?? 0, columns: columns), rows: rows ?? 0,
                         touch: { trip in if let now = model.trip(trip) { Task { await ImageLoader.shared.expect(now.photos) } } }, open: open)
                if hasLine { seeAll("Trips", .trips, isOn: total > shown.count) }
            }
            .modifier(Room(isEmpty: isKnown && shown.isEmpty)))
        }
    }

    @ViewBuilder private func albums(in width: CGFloat) -> some View {
        let columns = HomeCount.columns(in: width, atLeast: AlbumsGrid.least(textSize), spacing: 12), all = model.recentAlbums, most = HomeCount.albums(of: all.count, columns: columns)
        let total = all.count + (model.shelves == nil && model.remembered?.hasMoreAlbums == true ? 1 : 0)
        let room = room(.albums), rows = room.map { HomeCount.rows(HomeCount.albums(of: $0, columns: columns), columns) }
        let hasLine = room.map { $0 > HomeCount.albums(of: $0, columns: columns) } ?? (total > most)
        let shown = all.prefix(rows.map { min(most, $0 * columns) } ?? most), isKnown = model.shelves != nil
        if rows != nil || !shown.isEmpty {
            keeps(.albums, isKnown: isKnown, isSame: rows == HomeCount.rows(most, columns) && hasLine == (total > most), section(heading("Albums", .albums)) {
                AlbumsGrid(columns: columns, shelves: [PhotoLibrary.Shelf(id: "recent", title: "", entries: shown.map { .album($0) })],
                           awaited: isKnown || !all.isEmpty ? 0 : HomeCount.albums(of: room ?? 0, columns: columns), room: (rows ?? 0) * columns, open: open)
                if hasLine { seeAll("Albums", .albums, isOn: total > shown.count) }
            }
            .modifier(Room(isEmpty: isKnown && shown.isEmpty)))
        }
    }

    @ViewBuilder private func types(in width: CGFloat) -> some View {
        let columns = HomeCount.columns(in: width, atLeast: textSize.isAccessibilitySize ? 280 : 160, spacing: 8), all = model.mediaTypes.count
        let room = room(.types), rows = room.map { HomeCount.rows($0, columns) }, isKnown = model.shelves != nil
        if rows != nil || all > 0 {
            keeps(.types, isKnown: isKnown, isSame: rows == HomeCount.rows(all, columns), section(Text("Media Types").font(.title2.bold())) {
                MediaTypes(columns: columns, awaited: isKnown || all > 0 ? 0 : room ?? 0, room: rows.map { $0 * columns }, open: open)
            }
            .modifier(Room(isEmpty: isKnown && all == 0)))
        }
    }

    private var limited: some View {
        HStack(alignment: .firstTextBaseline) {
            // As tall as the longest it can say, so that the number moves nothing when it is known.
            Text("Louppe can see \(CardWords.count(88_888))").hidden().accessibilityHidden(true)
                .overlay(alignment: .topLeading) { if model.isLoaded { Text("Louppe can see \(CardWords.count(model.photos.count))") } }
            Spacer()
            Button("Choose More") { picksMore = true }.buttonStyle(.glass)
        }
    }
}

/// Stands where something is on its way: its name, and a wheel once that takes longer than a glance. It takes
/// no touch, so nothing can be tapped that another page is about to cover.
private struct Pause: View {
    let title: String
    /// In the place of Home, which has no bar for the name.
    var isRoot = false
    @State private var isSlow = false

    var body: some View {
        Color.clear
            .overlay { if isSlow { ProgressView() } }
            .overlay(alignment: .top) { if isRoot { Text(title).font(.headline).lineLimit(1).frame(height: 44).padding(.horizontal, 60) } }
            .navigationTitle(isRoot ? "Louppe" : title).navigationBarTitleDisplayMode(.inline)
            .allowsHitTesting(false)
            .task {
                do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
                isSlow = true
            }
    }
}

/// A part that turned out empty while its room is kept: nothing to see or touch, and nothing below it moves.
private struct Room: ViewModifier {
    let isEmpty: Bool
    func body(content: Content) -> some View { content.opacity(isEmpty ? 0 : 1).allowsHitTesting(!isEmpty).accessibilityHidden(isEmpty) }
}

/// A wheel, once what it stands for has taken longer than a second.
private struct Wheel: View {
    @State private var isSlow = false

    var body: some View {
        ProgressView().opacity(isSlow ? 1 : 0).frame(maxWidth: .infinity, minHeight: 80)
            .task { if (try? await Task.sleep(for: .seconds(1))) != nil { isSlow = true } }
    }
}

/// Stands apart, so that Home is not drawn again with every bit of an import.
private struct ImportWatch: View {
    @Environment(LouppeModel.self) private var model
    @Binding var isUnderway: Bool
    var body: some View { Color.clear.onChange(of: model.cards.importer.progress != nil, initial: true) { isUnderway = $1 } }
}

/// Days he chooses: at first the week up to the newest photo.
@MainActor private struct ChosenDays: @MainActor DynamicProperty {
    @Environment(LouppeModel.self) private var model
    @State var start = Date()
    @State var end = Date()
    /// He chose a day himself, so the days are no longer set for him.
    @State private var hasChosen = false

    var source: Source { model.source(from: start, to: end) }
    /// Nil while older photos may still be on their way.
    var count: Int? { model.knows(since: min(start, end)) ? source.photos.count : nil }
    var newest: Date? { model.photos.last?.date }

    func follow() {
        guard let newest, !hasChosen else { return }
        end = newest
        start = Calendar.current.date(byAdding: .day, value: -6, to: newest) ?? newest
    }

    func chosen(_ day: Binding<Date>) -> Binding<Date> { Binding { day.wrappedValue } set: { day.wrappedValue = $0; hasChosen = true } }
}

/// Any other days, in the line of the buttons for the last days: one glass from the first day to the last, and the
/// way to what they hold. Only a wide window has the room.
struct DaysInLine: View {
    let open: (Source) -> Void
    private var days = ChosenDays()
    init(open: @escaping (Source) -> Void) { self.open = open }

    var body: some View {
        let count = days.count, hasPhotos = (count ?? 0) > 0, show = { open(days.source) }
        HStack(spacing: 0) {
            DayButton(name: "From", day: days.chosen(days.$start), style: RangePart(leading: 14, trailing: 8))
            Text("–").font(.subheadline).foregroundStyle(Color.quiet).accessibilityHidden(true)
            DayButton(name: "To", day: days.chosen(days.$end), style: RangePart(leading: 8, trailing: 12))
            Divider().frame(height: 20)
            Button(action: show) {
                HStack(spacing: 5) {
                    // At least the room of two digits, which it has while it counts. Only the end of the glass moves with more.
                    ZStack { Text("88").hidden(); (count.map { Text("\($0)") } ?? Text("…")).rolls(with: count) }
                    Image(systemName: "chevron.forward").imageScale(.small).fontWeight(.semibold)
                }
            }
            .monospacedDigit().buttonStyle(RangePart(leading: 12, trailing: 14)).disabled(!hasPhotos).reached(isOn: hasPhotos, open: show)
            .accessibilityLabel(count.map { "Open " + CardWords.count($0) } ?? "Open")
        }
        .glassEffect(.regular.interactive(), in: .capsule)
        .onChange(of: days.newest, initial: true) { days.follow() }
    }
}

/// The same choice in a sheet, where the line has no room for it.
private struct DatesSheet: View {
    @Environment(\.dismiss) private var dismiss
    let open: (Source) -> Void
    private var days = ChosenDays()
    init(open: @escaping (Source) -> Void) { self.open = open }

    var body: some View {
        NavigationStack {
            Form {
                DayRow(name: "From", day: days.chosen(days.$start))
                DayRow(name: "To", day: days.chosen(days.$end))
                LabeledContent("Items") { (days.count.map { Text("\($0)") } ?? Text("…")).monospacedDigit().foregroundStyle(Color.quietOnGlass) }
            }
            .navigationTitle("Dates").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", systemImage: "xmark") { dismiss() }.keyboardShortcut(.cancelAction) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Open") { let chosen = days.source; dismiss(); open(chosen) }.disabled((days.count ?? 0) == 0).keyboardShortcut(.defaultAction)
                }
            }
        }
        // Glass at half height, and room for the largest text above that.
        .presentationDetents([.medium, .large])
        // Also when the photos are read after the sheet has opened.
        .onChange(of: days.newest, initial: true) { days.follow() }
    }
}

/// A part of the glass that the days share, as high as the buttons beside it.
private struct RangePart: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    let leading: CGFloat, trailing: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline).lineLimit(1).fixedSize()
            .foregroundStyle(isEnabled ? AnyShapeStyle(Color.louppeAccent) : AnyShapeStyle(.tertiary))
            .padding(.leading, leading).padding(.trailing, trailing).padding(.vertical, 6).frame(minHeight: 44)
            .opacity(configuration.isPressed ? 0.6 : 1)
            .contentShape(.rect)
            .pointed(.capsule, isOn: isEnabled)
    }
}

/// One of the two days, which opens a calendar.
private struct DayButton: View {
    let name: String
    @Binding var day: Date
    let style: RangePart
    @State private var isOpen = false

    /// A day and a month of two digits each, whose room every day has.
    private static let long = Calendar(identifier: .gregorian).date(from: DateComponents(year: 2028, month: 12, day: 28)) ?? .now

    var body: some View {
        let open = { isOpen = true }
        Button(action: open) { ZStack { Text(DayWords.write(Self.long)).hidden(); Text(DayWords.write(day)) } }
            .monospacedDigit().buttonStyle(style).reached(open: open)
            .modifier(DayPicking(name: name, day: $day, isOpen: $isOpen))
    }
}

/// The same in the sheet. The whole line takes the tap. Not iOS's own field for a day, which leaves the Date Format
/// in Settings aside and writes the name of the month.
private struct DayRow: View {
    let name: String
    @Binding var day: Date
    @State private var isOpen = false

    var body: some View {
        Button { isOpen = true } label: {
            LabeledContent {
                Text(DayWords.write(day)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.5).foregroundStyle(Color.primary)
                    .padding(.horizontal, 12).padding(.vertical, 6).background(.fill.tertiary, in: .capsule)
            } label: { Text(name).foregroundStyle(Color.primary) }
        }
        // From the line and not from the day, or the calendar stands beside that, where a phone is too narrow for it.
        .modifier(DayPicking(name: name, day: $day, isOpen: $isOpen))
    }
}

/// The calendar of a button for a day. A day chosen in it closes it.
private struct DayPicking: ViewModifier {
    let name: String
    @Binding var day: Date
    @Binding var isOpen: Bool

    func body(content: Content) -> some View {
        content
            .accessibilityLabel(name).accessibilityValue(day.formatted(date: .complete, time: .omitted))
            .popover(isPresented: $isOpen) {
                DatePicker(name, selection: $day, displayedComponents: .date)
                    .datePickerStyle(.graphical).labelsHidden().frame(width: 320).padding(8)
                    // On a phone it would be a sheet over the sheet.
                    .presentationCompactAdaptation(.popover)
            }
            .onChange(of: day) { isOpen = false }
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
