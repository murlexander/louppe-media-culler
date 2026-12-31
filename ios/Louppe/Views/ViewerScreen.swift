import SwiftUI

/// Where the viewer is: which scene, which shot, and what stands next to it.
@MainActor @Observable
final class Viewer {
    private(set) var scenes: [Stack]
    private(set) var scene: Int
    /// The shot in the first pane, and the one in the second when two are shown.
    private(set) var shots: [Int] = [0]
    /// The pane that decisions and the filmstrip act on.
    var active = 0
    /// The stroke that is under way, on the strip or on the photo. It changes with every
    /// move of the finger, so only what shows of it is watched: `leaning` and `verdict`.
    @ObservationIgnored private(set) var stroke: FlowTouch?
    /// Where the stroke points, and what lifting now would mark.
    private(set) var leaning: Decision?
    private(set) var verdict: Decision?
    /// The photo a stroke decides about, from the moment it began to decide.
    @ObservationIgnored private(set) var aimed: String?
    /// Every photo in the shown order, whatever stack it stands in, and where each scene begins.
    private(set) var ids: [String] = []
    @ObservationIgnored private var starts: [Int] = []

    init(scenes: [Stack], scene: Int, shot: Int) {
        self.scenes = scenes
        self.scene = scene
        shots = [shot]
        line()
    }

    init(scenes: [Stack], photo: String) {
        self.scenes = scenes
        scene = scenes.firstIndex { $0.photos.contains { $0.id == photo } } ?? 0
        shots = [scenes[scene].photos.firstIndex { $0.id == photo } ?? 0]
        line()
    }

    private func line() {
        ids = scenes.flatMap { $0.photos.map(\.id) }
        var next = 0
        starts = scenes.map { stack in defer { next += stack.count }; return next }
    }

    /// Takes the stroke as it is now, or the end of it.
    func aim(_ touch: FlowTouch?) {
        stroke = touch
        if leaning != touch?.leaning { leaning = touch?.leaning }
        if verdict != touch?.verdict { verdict = touch?.verdict }
        if touch?.isDeciding == true { aimed = aimed ?? photo.id } else { aimed = nil }
    }

    /// The finger lifted. Answers the mark to give, and only when the photo that the stroke
    /// decided about is still the one in view: not one that took its place meanwhile.
    func lift() -> Decision? {
        defer { aim(nil) }
        guard let verdict = stroke?.verdict, aimed == photo.id else { return nil }
        return verdict
    }

    /// While he looks closely: the photo in view, the one in the other pane, and the ones beside
    /// it, the one he is heading for first. Three at most.
    func closeUp(heading: Int) -> [String] {
        let way = heading < 0 ? -1 : 1
        var wanted = [photo.id] + shots.map { stack.photos[min($0, stack.count - 1)].id }
        wanted += [place + way, place - way].filter { ids.indices.contains($0) }.map { ids[$0] }
        var seen: Set<String> = []
        return Array(wanted.filter { seen.insert($0).inserted }.prefix(3))
    }

    var count: Int { ids.count }
    /// The place of the photo in view among all photos.
    var place: Int { starts[scene] + shot }
    func id(at place: Int) -> String { ids[place] }

    /// Shows the photo at a place among all photos. Two at once give way to it.
    func go(to place: Int) {
        guard ids.indices.contains(place) else { return }
        // The last scene that begins at or before the place.
        var low = 0, high = starts.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if starts[middle] <= place { low = middle } else { high = middle - 1 }
        }
        scene = low
        active = 0
        shots = [place - starts[low]]
    }

    /// Goes on or back by so many photos and stops at either end. Of two at once the chosen one changes,
    /// within the stack. Returns how far it went.
    @discardableResult
    func walk(_ by: Int) -> Int {
        guard !isPair else {
            let way = by.signum()
            return (0..<abs(by)).prefix { _ in step(way) }.count * way
        }
        let from = place, to = max(0, min(count - 1, from + by))
        if to != from { go(to: to) }
        return to - from
    }

    /// Takes in stacks that were split, joined or changed in Photos, and stays on the photo in view,
    /// or goes to another. Returns false when nothing is left to show.
    @discardableResult
    func update(_ scenes: [Stack], showing wanted: String? = nil) -> Bool {
        guard !scenes.isEmpty else { return false }
        let old = shots.map { stack.photos[min($0, stack.count - 1)].id }, date = photo.date
        let target = wanted ?? old[active]
        func find(_ id: String) -> (scene: Int, shot: Int)? {
            for (index, stack) in scenes.enumerated() {
                if let shot = stack.photos.firstIndex(where: { $0.id == id }) { return (index, shot) }
            }
            return nil
        }
        // A photo deleted in Photos gives way to the next one taken.
        let place = find(target) ?? (scenes.firstIndex { $0.date >= date } ?? scenes.count - 1, 0)
        let other = isPair && wanted == nil ? find(old[1 - active]) : nil
        self.scenes = scenes
        line()
        scene = place.scene
        if let other, other.scene == place.scene, other.shot != place.shot {
            shots = active == 0 ? [place.shot, other.shot] : [other.shot, place.shot]
        } else {
            shots = [place.shot]
            active = 0
        }
        return true
    }

    var stack: Stack { scenes[scene] }
    var shot: Int { shots[active] }
    var photo: Photo { stack.photos[shot] }
    var isPair: Bool { shots.count == 2 }

    func select(_ shot: Int) {
        // Choosing the shot that is already in the other pane moves there instead of doubling it.
        if let pane = shots.firstIndex(of: shot) { active = pane } else { shots[active] = shot }
    }

    /// The next shot of the stack, skipping the one in the other pane. False at the end of the stack.
    private func step(_ by: Int) -> Bool {
        var next = shot + by
        if next == shots[1 - active] { next += by }
        guard stack.photos.indices.contains(next) else { return false }
        shots[active] = next
        return true
    }

    func move(_ by: Int) {
        guard scenes.indices.contains(scene + by) else { return }
        scene += by
        active = 0
        let first = by > 0 || stack.count == 1 ? 0 : stack.count - 1
        shots = isPair && stack.count > 1 ? [0, 1] : [first]
    }

    func togglePair() {
        guard stack.count > 1 else { return }
        if isPair { shots = [shot]; active = 0 } else {
            let other = shot + 1 < stack.count ? shot + 1 : shot - 1
            shots = [shot, other]
            active = 1
        }
    }
}

struct ViewerScreen: View {
    @Environment(LouppeModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.verticalSizeClass) private var heightClass
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.scenePhase) private var phase
    @State private var viewer: Viewer
    @State private var zoom = SharedZoom()
    @State private var clips = [Clip(), Clip()]
    @State private var isShown = false
    @State private var pull: CGFloat = 0
    @State private var notice: String?
    @State private var preloader = Preloader()
    /// 1 while he goes forwards, -1 backwards: more is read ahead on that side.
    @State private var heading = 1
    /// Lets the photos run on while the thumb rests at an end of the strip.
    @State private var running: Task<Void, Never>?
    /// The end of the list was felt and said in this touch.
    @State private var saidEnd = false
    @State private var thumb = ThumbTouch(fingers: FingerCount())
    /// Which of two photos at once the finger is on.
    @State private var touched: Int?
    @State private var presses = Presses()
    /// Where Yes and No stand in the window.
    @State private var places: [Decision: CGRect] = [:]
    /// What the system keeps free at the lower edge.
    @State private var edge: CGFloat = 0
    /// Zoomed in far enough to judge sharpness.
    @State private var isClose = false
    private let scan: Scan
    private let close: (Stack, String?) -> Void

    init(scan: Scan, viewer: Viewer, close: @escaping (Stack, String?) -> Void) {
        self.scan = scan
        _viewer = State(initialValue: viewer)
        self.close = close
    }

    private var decision: Decision? { model.decisions[viewer.photo.id] }
    private var ids: [String] { viewer.stack.photos.map(\.id) }
    /// A phone on its side: the photo takes the whole height, and everything else stands beside it.
    private var isLow: Bool { heightClass == .compact }
    /// An iPad or an open iPhone Duo held sideways: the buttons stand at the right edge, where the
    /// thumb is, and the photo takes their row. A Duo that stands half open keeps them below the fold.
    @State private var isSideways = false

    var body: some View {
        watched
            // A turned phone builds the strip anew, and an app that leaves the front hears no more of the finger.
            .onChange(of: isLow) { endStroke() }
            .onChange(of: phase) {
                if phase != .active { endStroke() }
                // Out of sight the large pictures only take memory. They are read again when he is back.
                zoom.isAway = phase == .background
                aim()
            }
            // A turn that leaves the strip where it is, such as from one side to the other, ends the stroke too.
            .background { TurnWatching { endStroke() } }
            // The thumb works at the lower edge: a push down there is not a swipe for the system.
            .defersSystemGestures(on: .bottom)
            .task(id: viewer.shots.map { viewer.stack.photos[$0].id }) {
                // Long enough to have looked at it, not just flipped past.
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { return }
                for shot in viewer.shots { model.saw(viewer.stack.photos[shot].id) }
            }
            .accessibilityAction(.escape) { leave() }
    }

    /// The screen, with what it reads and lets go of as the photo and the zoom change.
    private var watched: some View {
        screen
            .onChange(of: scan.stacks) {
                if !viewer.update(scan.stacks) { close(viewer.stack, nil) }
            }
            .task(id: viewer.stack) {
                for photo in viewer.stack.photos.prefix(60) { CloudState.shared.check(photo.id) }
            }
            // The zoom stays from photo to photo, so that two of them can be judged on the same detail.
            .onChange(of: viewer.photo.id, initial: true) {
                // A photo that took the place of the one a stroke decided about gets no mark from it.
                if let aimed = viewer.aimed, aimed != viewer.photo.id { endStroke() }
                aim()
                presses.show(viewer.photo.id, at: ProcessInfo.processInfo.systemUptime)
            }
            .onChange(of: viewer.ids) { aim() }
            .onChange(of: isClose) { aim() }
            // A card that came back, or a photo edited in Photos: what could not be read is asked for again.
            .onChange(of: PhotoEdits.shared.count) { aim() }
            .onChange(of: viewer.isPair) { if !viewer.isPair { clips[1].end() } }
            .onDisappear {
                endStroke()
                for clip in clips { clip.end() }
                preloader.stop()
                ImageLoader.shared.keepSharp([])
            }
            .onAppear {
                Touch.prepare()
                // A second finger ends a stroke without a mark, wherever it comes down.
                thumb.fingers.joined = { endStroke() }
                thumb.fingers.landed = { [presses] in presses.land($0, at: $1) }
                thumb.stroke = { stroke($0) }
                zoom.changed = { isClose = zoom.isClose }
            }
    }

    private var screen: some View {
        Group { if isLow { low } else { upright } }
        // The black around the photo hears the thumb as the photo does. Buttons and the strip lie over it.
        .background { ThumbArea(place: .photo).ignoresSafeArea() }
        .background { Color.surround.opacity(1 - Double(min(pull, 300)) / 500).ignoresSafeArea() }
        .background { keys }
        .background { FingerWatching(fingers: thumb.fingers, thumb: thumb) }
        .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.bottom } action: { edge = $0 }
        #if DEBUG
        .background { if FlickClock.isOn { TouchWatching() } }
        #endif
        .preferredColorScheme(.dark)
        .environment(\.colorScheme, .dark)
        .tint(.louppeAccent)
        .opacity(isShown ? 1 : 0)
        .scaleEffect(isShown || reduceMotion ? 1 : 0.97)
        .onAppear { withAnimation(.easeOut(duration: 0.18)) { isShown = true } }
    }

    /// The photo, the strip under it, and one row for the thumbs. Undo stands over the black at the top left, as in
    /// the grid, and what a stack needs at the top right.
    private var upright: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                undoButton
                shareButton
                Spacer(minLength: 4)
                stackTools
                deleteButton
            }
            .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 8)
            // Beside the buttons of an iPad window that does not fill the screen.
            .containerCornerOffset(.leading, sizeToFit: true)
            // In the middle of the photo, not of the window.
            .overlay { if isSideways { position.padding(.horizontal, 120).padding(.trailing, Self.column) } }
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            // One tree for both places of the buttons, so that a turned iPad keeps the zoom.
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    photoArea
                    if isStack { stackRow }
                    rail.padding(.bottom, isSideways ? lift : 0)
                }
                if isSideways {
                    VStack(spacing: 12) { yes; no }
                        .frame(width: Self.column - 30).frame(maxHeight: 460)
                        .padding(.leading, 14).padding(.trailing, 16).padding(.vertical, 12)
                        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                }
            }
            if !isSideways {
                controls
                    .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 6)
                    .dynamicTypeSize(...DynamicTypeSize.accessibility2)
            }
        }
        .onGeometryChange(for: Bool.self) { $0.size.width > $0.size.height && $0.size.width >= 700 && $0.foldAcross == nil } action: { isSideways = $0 }
    }

    /// How much of an iPad on its side Yes and No take, with the black around them.
    private static let column: CGFloat = 106

    /// A phone on its side: all buttons stand at the right, under one thumb, and the strip runs along the lower edge
    /// from one side to the other.
    private var low: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                photoArea.ignoresSafeArea(edges: .top)
                if isStack { Filmstrip(viewer: viewer, decisions: model.decisions, axis: .vertical).ignoresSafeArea(edges: .top) }
                VStack(spacing: 8) {
                    position
                    HStack(spacing: 8) { undoButton; shareButton; deleteButton }
                    if isStack { HStack(spacing: 8) { stackTools } }
                    // Beside each other where a stack needs the height for its own buttons.
                    if isStack { HStack(spacing: 8) { no; yes }; onlyThis } else { yes; no }
                }
                .frame(width: 148)
                // The side of a closed iPhone Duo has no safe area to keep them off the edge.
                .padding(.leading, 10).padding(.trailing, 12).padding(.top, 12).padding(.bottom, 4)
                .dynamicTypeSize(...DynamicTypeSize.xxLarge)
            }
            // As low as it can be: with less room a push down gets so short that a slanted slide marks No.
            Rail(viewer: viewer, decisions: model.decisions, widest: .infinity) { walk($0) }
                .ignoresSafeArea(edges: .horizontal)
                .padding(.bottom, 14)
        }
        .ignoresSafeArea(edges: .bottom)
    }

    private var rail: some View { Rail(viewer: viewer, decisions: model.decisions) { walk($0) } }

    /// A strip with nothing under it stands just high enough for the shortest push down from its
    /// lowest part. The bar of the system at the edge takes most of that.
    private var lift: CGFloat { max(0, FlowTouch.leastRoom - edge) }

    private var photoArea: some View {
        panes
            .modifier(AboveFold())
            .offset(y: pull)
            .scaleEffect(1 - min(pull, 300) / 1500)
            .overlay {
                if let leaning = viewer.leaning {
                    // High up for either verdict, where a thumb that works low never covers it.
                    VerdictSign(verdict: leaning, isArmed: viewer.verdict != nil, clears: clears(leaning))
                        .frame(maxHeight: .infinity, alignment: .top)
                        .padding(.top, 48)
                        .allowsHitTesting(false)
                }
            }
            .overlay {
                if let verdict = viewer.verdict {
                    Rectangle().strokeBorder(clears(verdict) ? Color(white: 0.6) : verdict == .yes ? Color.yes : .no, lineWidth: 5).allowsHitTesting(false)
                }
            }
            .overlay(alignment: .bottom) { Notices(text: $notice).padding(.bottom, viewer.photo.isVideo ? ClipBar.height + 18 : 8) }
    }

    // MARK: Parts

    private var undoButton: some View {
        Button("Undo", systemImage: "arrow.uturn.backward", action: undo)
            .buttonStyle(ViewerButton())
            .disabled(scan.dropped.isEmpty && !model.decisions.canUndo(in: scan.ids))
    }

    private var shareButton: some View { ShareButton(count: 1, action: share).buttonStyle(ViewerButton()) }

    /// The photo in view, or of two at once the chosen one.
    private func share() { model.share([viewer.photo.id], from: .viewer) }

    /// Nothing on a card is ever deleted.
    @ViewBuilder private var deleteButton: some View {
        if scan.source.card == nil { DeleteButton(id: viewer.photo.id, tapped: { delete($0) }, held: { drop($0) }).disabled(scan.isDeleting) }
    }

    /// What compares, splits and joins is there only while a stack is open.
    private var isStack: Bool { viewer.stack.count > 1 }

    @ViewBuilder private var stackTools: some View {
        if isStack {
            Button(viewer.isPair ? "One" : "Two at once", systemImage: viewer.isPair ? "rectangle" : "rectangle.split.2x1") {
                withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) { viewer.togglePair() }
            }
            .buttonStyle(ViewerButton())
            stackMenu
        }
    }

    /// The shots of the stack, and the button that keeps the one in view.
    @ViewBuilder private var stackRow: some View {
        let shots = Filmstrip(viewer: viewer, decisions: model.decisions, axis: .horizontal)
        if textSize.isAccessibilitySize {
            shots
            onlyThis.padding(.horizontal, 16).padding(.top, 8).dynamicTypeSize(...DynamicTypeSize.accessibility2)
        } else {
            HStack(spacing: 0) { shots; onlyThis.fixedSize(horizontal: true, vertical: false).padding(.top, 8).padding(.trailing, 16) }
        }
    }

    private var position: some View {
        VStack(spacing: 1) {
            Text("\(viewer.place + 1) of \(viewer.count)").font(.headline).monospacedDigit()
            // A narrow phone and the largest text leave room for the time only.
            // The day stands above the grid.
            ViewThatFits(in: .horizontal) {
                if !textSize.isAccessibilitySize { Text(viewer.photo.when(.dateTime.day().month().hour().minute())) }
                Text(viewer.photo.when(.dateTime.hour().minute()))
            }
            .font(.caption).foregroundStyle(Color.quiet)
            PhotoStatus(id: viewer.photo.id).font(.caption).foregroundStyle(Color.quiet)
        }
        .foregroundStyle(.white)
        .lineLimit(1).minimumScaleFactor(0.6)
        // The black hears a thumb that comes down on it.
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("position")
    }

    /// Mends a stack that holds too much or too little.
    private var stackMenu: some View {
        Menu("Group", systemImage: "square.stack") {
            if viewer.stack.shotCount > 1 {
                Section {
                    Button("Take This Shot Out", systemImage: "rectangle.portrait.and.arrow.right") { takeOut() }
                    if viewer.stack.start(of: viewer.shot) > 0 { Button("Split Before This Shot", systemImage: "square.split.1x2") { split() } }
                }
            }
            Section {
                if viewer.scene > 0 { Button("Join with Previous Group", systemImage: "arrow.up") { join(-1) } }
                if viewer.scene + 1 < viewer.scenes.count { Button("Join with Next Group", systemImage: "arrow.down") { join(1) } }
            }
            if viewer.stack.count > 1 {
                Section {
                    Button("Mark All \(viewer.stack.count) Shots No", systemImage: "xmark") { model.change { $0.mark(ids, .no) } }
                    if !model.decisions.marked(in: Set(ids)).isEmpty { Button("Clear the Marks in This Group", systemImage: "eraser") { clearStack() } }
                }
            }
        }
        .buttonStyle(ViewerButton())
    }

    private var panes: some View {
        GeometryReader { space in
            let sideBySide = Self.isSideBySide(space.size, ratio: viewer.photo.aspectRatio)
            let layout = sideBySide ? AnyLayout(HStackLayout(spacing: 3)) : AnyLayout(VStackLayout(spacing: 3))
            layout {
                ForEach(viewer.shots.indices, id: \.self) { index in
                    pane(index)
                }
            }
        }
    }

    /// Whichever way leaves the two photos larger.
    static func isSideBySide(_ size: CGSize, ratio: Double) -> Bool {
        func width(_ pane: CGSize) -> Double { min(pane.width, pane.height * ratio) }
        return width(CGSize(width: size.width / 2, height: size.height)) >= width(CGSize(width: size.width, height: size.height / 2))
    }

    private func pane(_ index: Int) -> some View {
        let photo = viewer.stack.photos[min(viewer.shots[index], viewer.stack.count - 1)]
        let edits = PhotoEdits.shared.count[photo.id, default: 0]
        return ClipPane(photo: photo, edits: edits, clip: clips[index], say: { notice = $0 }) { player in
            ZoomPane(photo: photo, edits: edits, player: player, zoom: zoom, index: index, tap: { viewer.active = index }, mayPinch: { viewer.stroke == nil || thumb.fingers.stirring > 1 }, pinched: { endStroke() }, mark: model.decisions[photo.id], actions: [
                // Of two at once, VoiceOver acts on the one it stands on.
                ("Yes", { viewer.active = index; answer(.yes) }), ("No", { viewer.active = index; answer(.no) }),
                ("Next photo", { viewer.active = index; say(1) }), ("Previous photo", { viewer.active = index; say(-1) }), ("Undo", { undo() }), ("Back to Grid", { leave() }),
            ])
        }
            .overlay(alignment: .bottomTrailing) {
                if viewer.isPair, let decision = model.decisions[photo.id] { Mark(decision: decision).padding(10).padding(.bottom, photo.isVideo ? ClipBar.height + 10 : 0) }
            }
            .overlay {
                if viewer.isPair, viewer.active == index { Rectangle().strokeBorder(Color.louppeAccent, lineWidth: 3).allowsHitTesting(false) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// No at the left, Yes at the right, and where he is between them.
    @ViewBuilder private var controls: some View {
        if textSize.isAccessibilitySize {
            VStack(spacing: 6) { position; HStack(spacing: 12) { no; yes } }
        } else {
            HStack(spacing: 8) {
                no.frame(maxWidth: 190)
                position.frame(maxWidth: .infinity)
                yes.frame(maxWidth: 190)
            }
        }
    }

    private var no: some View {
        Button("No", systemImage: "xmark") { if presses.isAbout(viewer.photo.id, at: places[.no] ?? .null) { answer(.no) } }
            .buttonStyle(VerdictButton(color: .no, fill: .noFill, isOn: clears(.no), height: isLow ? 44 : 54, isTall: isLow || isSideways, isNarrow: isLow ? isStack : isSideways))
            .accessibilityAddTraits(clears(.no) ? .isSelected : [])
            // VoiceOver presses without a finger.
            .accessibilityAction { answer(.no) }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { places[.no] = $0 }
    }

    private var yes: some View {
        Button("Yes", systemImage: "checkmark") { if presses.isAbout(viewer.photo.id, at: places[.yes] ?? .null) { answer(.yes) } }
            .buttonStyle(VerdictButton(color: .yes, fill: .yesFill, isOn: clears(.yes), height: isLow ? 44 : 54, isTall: isLow || isSideways, isNarrow: isLow ? isStack : isSideways))
            .accessibilityAddTraits(clears(.yes) ? .isSelected : [])
            .accessibilityAction { answer(.yes) }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { places[.yes] = $0 }
    }

    private var onlyThis: some View {
        Button("Only This") { keepOnly() }
            .buttonStyle(VerdictButton(color: .yes, fill: .yesFill, isOn: false, height: isLow ? 44 : 54))
            .accessibilityHint("Marks this shot Yes and the others you have looked at No, and returns to the grid")
    }

    // MARK: Going on and marking

    /// Goes on or back through all the photos, in place. An end is felt and said, once in a touch.
    @discardableResult
    private func walk(_ by: Int) -> Int {
        guard by != 0 else { return 0 }
        let moved = viewer.walk(by)
        if moved != 0 {
            heading = by > 0 ? 1 : -1
            // What was said belonged to the photo before.
            notice = nil
            Touch.next()
        }
        if moved != by, viewer.stroke == nil || !saidEnd {
            saidEnd = true
            Touch.end()
            let what = viewer.isPair ? "shot" : viewer.photo.isVideo ? "video" : "photo"
            notice = by > 0 ? "Last \(what)" : "First \(what)"
        }
        return moved
    }

    /// VoiceOver went on or back, and hears which photo came.
    private func say(_ by: Int, after words: String = "") {
        guard walk(by) != 0 || !words.isEmpty else { return }
        AccessibilityNotification.Announcement("\(words)\(viewer.place + 1) of \(viewer.count), \(decision.name)").post()
    }

    /// Whether this mark takes the photo's own away. Of a pair with one file marked so, it marks the other,
    /// so its button is not lit.
    private func clears(_ decision: Decision) -> Bool { model.decisions.isWhole(viewer.photo.id, decision) }

    /// Yes or No from a button, a key or VoiceOver. The next photo comes, in its stack first and then in the
    /// next one, and the last one stays and says so. One that takes a mark away stays, and so does one of two
    /// at once, which he is comparing.
    private func answer(_ decision: Decision) {
        let stays = clears(decision) || viewer.isPair, words = mark(decision)
        if stays { AccessibilityNotification.Announcement(words).post() } else { say(1, after: "\(words). ") }
    }

    /// Yes or No for the photo in view. The same mark again takes it away. Answers what was done.
    private func mark(_ decision: Decision) -> String {
        let id = viewer.photo.id, clears = clears(decision)
        model.change { $0.toggle(id, decision) }
        if clears { Touch.cleared() } else if decision == .yes { Touch.yes() } else { Touch.no() }
        return clears ? "Unmarked" : decision == .yes ? "Marked Yes" : "Marked No"
    }

    /// One finger, on the strip, on the photo or on the black around it. FlowTouch knows what it means.
    private func stroke(_ event: Stroke) {
        switch event {
        case .began(let point, let ground, let width, let above, let below, let pane):
            endStroke()
            // A stroke belongs to one finger. With another one down it is something else, such as a pinch.
            // Zoomed in, a finger moves the photo about, and only the strip goes through the photos.
            guard isShown, thumb.fingers.down <= 1, ground == .strip || !zoom.isIn else { return }
            (notice, saidEnd, touched) = (nil, false, pane)
            Touch.prepare()
            viewer.aim(FlowTouch(at: point, on: ground, above: above, below: below))
            running = Task {
                while !Task.isCancelled {
                    try? await Task.sleep(for: FlowTouch.tick)
                    guard !Task.isCancelled, var touch = viewer.stroke else { return }
                    let by = touch.runOn(width: width)
                    if by != 0 {
                        let moved = walk(by)
                        // At the end of the list it rests, and goes on when the thumb turns round.
                        if moved != by { touch.blocked(by - moved) }
                    }
                    viewer.aim(touch)
                }
            }
        case .moved(let point, let speed, let time):
            guard var touch = viewer.stroke else { return }
            let armed = touch.verdict
            let by = touch.move(to: point, speed: speed, at: time)
            // Of two at once it is about the one it began on.
            if !touch.isResting, let pane = touched, viewer.isPair { (viewer.active, touched) = (pane, nil) }
            if by != 0 {
                let moved = walk(by)
                if moved != by { touch.blocked(by - moved) }
            }
            if touch.verdict != nil, touch.verdict != armed { Touch.armed() }
            viewer.aim(touch)
            if touch.isClosing { pull = touch.fall }
        case .ended(let tap, let falling):
            running?.cancel()
            let wasResting = viewer.stroke?.isResting == true
            if viewer.stroke?.closes(speed: falling) == true {
                viewer.aim(nil)
                leave()
            } else if let verdict = viewer.lift() {
                AccessibilityNotification.Announcement(mark(verdict)).post()
            } else if let tap, wasResting {
                walk(tap)
            }
            settle()
        case .cancelled:
            endStroke()
        case .tapped(let side):
            // One of two thumbs that tap the strip in turn. No stroke is under way, so nothing is marked.
            endStroke()
            walk(side)
        }
    }

    /// Ends the stroke under way without a mark.
    private func endStroke() {
        running?.cancel()
        running = nil
        viewer.aim(nil)
        settle()
    }

    /// The photo goes back to its place when a pull did not close the viewer.
    private func settle() { if pull != 0, isShown { withAnimation(.snappy) { pull = 0 } } }

    /// Reads the pictures around the photo in view, and keeps the large ones while he looks closely.
    private func aim() {
        preloader.aim(at: viewer.place, in: viewer.ids, heading: heading)
        ImageLoader.shared.keepSharp(isClose && !zoom.isAway ? viewer.closeUp(heading: heading) : [])
    }

    // MARK: Actions

    private func leave() { leave(saying: nil) }

    private func leave(saying words: String?) {
        guard isShown else { return }
        let last = viewer.stack
        withAnimation(.easeIn(duration: 0.14)) { isShown = false } completion: { close(last, words) }
    }

    private func keepOnly() {
        model.saw(viewer.photo.id)
        model.change { $0.keepOnly(viewer.photo.id, of: ids, seen: model.seen) }
        let open = ids.count { model.decisions[$0] == nil }
        leave(saying: open == 0 ? nil : open == 1 ? "1 shot you have not looked at stays unmarked" : "\(open) shots you have not looked at stay unmarked")
    }

    /// The one that comes when this photo goes: the next one, or before the end the one before.
    private func neighbour(of id: String) -> String? {
        guard let place = viewer.ids.firstIndex(of: id) else { return nil }
        return place + 1 < viewer.count ? viewer.ids[place + 1] : place > 0 ? viewer.ids[place - 1] : nil
    }

    /// iOS asks, and that is the only question.
    private func delete(_ id: String) {
        guard let photo = scan.source.photos.first(where: { $0.id == id }) else { return }
        let next = neighbour(of: id)
        Task {
            if let why = await Deletion().refusal(of: photo, dropping: false, in: scan) { notice = why; return }
            let words = await Deletion().run(Removal.of([photo], canDelete: scan.canDelete), in: scan, model)
            if !scan.ids.contains(id) { viewer.update(scan.stacks, showing: next) }
            if let words { notice = words }
        }
    }

    /// Gone at once. No app can delete without iOS asking, so it asks about all of them when he leaves.
    private func drop(_ id: String) {
        guard let photo = scan.source.photos.first(where: { $0.id == id }) else { return }
        Task {
            if let why = await Deletion().refusal(of: photo, dropping: true, in: scan) { notice = why; Touch.end(); return }
            // The viewer was closed meanwhile, or a second press was faster: iOS would not ask about it any more.
            guard isShown, viewer.ids.contains(id), let next = neighbour(of: id) ?? viewer.ids.first else { return }
            scan.drop(id)
            Touch.no()
            // With nothing left the viewer closes by itself.
            guard viewer.update(scan.stacks, showing: next) else { return }
            notice = "\(scan.dropped.count) to delete when you close"
            AccessibilityNotification.Announcement("\(notice!). \(viewer.place + 1) of \(viewer.count)").post()
        }
    }

    private func undo() {
        if let id = scan.takeBackDrop(model.decisions) {
            viewer.update(scan.stacks, showing: id)
            notice = "Not deleted"
            return
        }
        guard let undone = model.undo(in: scan.ids) else { return }
        notice = undone.text(videos: scan.videos)
        // The marks too, or a photo that the filter hid again would be missing from the list.
        scan.take(model.decisions)
        let scenes = scan.stacks
        // Go where the change is, unless it is in view already.
        let isInView = viewer.shots.contains { undone.ids.contains(viewer.stack.photos[$0].id) }
        let target = isInView ? nil : undone.ids.first { id in scenes.contains { $0.photos.contains { $0.id == id } } }
        viewer.update(scenes, showing: target)
    }

    private func regroup(_ lists: [[Photo]], as act: Decisions.Act, showing id: String, saying words: String) {
        model.change { $0.group(lists.map { $0.map(\.id) }, as: act) }
        scan.take(model.decisions)
        viewer.update(scan.stacks, showing: id)
        notice = words
    }

    private func clearStack() {
        let marked = model.decisions.marked(in: Set(ids))
        model.change { $0.mark(marked, nil) }
        notice = Decisions.cleared(marked.count)
    }

    private func takeOut() {
        let photos = viewer.stack.photos, shot = viewer.shot
        let taken = photos.filter { $0.shot.id == photos[shot].shot.id }, rest = photos.filter { !taken.contains($0) }
        // The menu may have been open while the other shots were deleted elsewhere.
        guard !rest.isEmpty else { return }
        regroup([rest, taken], as: .split, showing: rest[min(shot, rest.count - 1)].id, saying: "Shot \(shot + 1) now stands alone")
    }

    private func split() {
        let photos = viewer.stack.photos, shot = viewer.stack.start(of: viewer.shot)
        guard shot > 0 else { return }
        regroup([Array(photos[..<shot]), Array(photos[shot...])], as: .split, showing: photos[shot].id, saying: "Split into \(shot) and \(photos.count - shot)")
    }

    private func join(_ by: Int) {
        guard viewer.scenes.indices.contains(viewer.scene + by) else { return }
        let photos = (viewer.stack.photos + viewer.scenes[viewer.scene + by].photos).sorted { $0.date < $1.date }
        regroup([photos], as: .join, showing: viewer.photo.id, saying: "\(photos.count) shots in one group")
    }

    private var keys: some View {
        // Return is "Only This" only where that button stands: on a photo alone it would mark it and leave.
        let onlyThis = isStack ? [Key("Only This", "\r") { keepOnly() }] : []
        return KeyCommands(isEnabled: true, keys: onlyThis + [
            // Held down, they would mark photos that he has not looked at.
            Key("Yes", "f", repeats: false) { answer(.yes) },
            Key("No", "d", repeats: false) { answer(.no) },
            Key("Two at Once", "s") { viewer.togglePair() },
            Key("Previous Shot", UIKeyCommand.inputLeftArrow) { walk(-1) },
            Key("Next Shot", UIKeyCommand.inputRightArrow) { walk(1) },
            Key("Previous Group", UIKeyCommand.inputUpArrow) { viewer.move(-1) },
            Key("Next Group", UIKeyCommand.inputDownArrow) { viewer.move(1) },
            Key("Undo", "z") { undo() },
            Key("Undo", "z", .command) { undo() },
            Key("Share", "s", .command, repeats: false) { share() },
            Key("Delete", UIKeyCommand.inputDelete, repeats: false) { if scan.source.card == nil { delete(viewer.photo.id) } },
            Key("Back to Grid", UIKeyCommand.inputEscape) { leave() },
            Key("Back to Grid", " ") { leave() },
        ])
    }
}

/// An iPhone Duo that stands half open like a laptop has a fold across the screen. The photo stands
/// above it, and the strip and the buttons lie flat under the thumbs. A fold from top to bottom is
/// left alone: half the width would make a photo too small to judge.
private struct AboveFold: ViewModifier {
    @State private var below: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .padding(.bottom, below)
            .onGeometryChange(for: CGFloat.self) { space in
                space.foldAcross.map { max(0, space.size.height - $0.minY) } ?? 0
            } action: { below = $0 }
    }
}

private extension GeometryProxy {
    /// The fold of an iPhone Duo that stands half open like a laptop, from one side to the other.
    var foldAcross: CGRect? {
        guard #available(iOS 27.1, *) else { return nil }
        return reservedRegions(kind: .division).first { $0.frame.width > $0.frame.height }?.frame
    }
}

struct Mark: View {
    let decision: Decision
    var font = Font.title2

    var body: some View {
        Image(systemName: decision == .yes ? "checkmark.circle.fill" : "xmark.circle.fill")
            .symbolRenderingMode(.palette)
            .foregroundStyle(.white, decision == .yes ? Color.yesFill : .noFill)
            .font(font)
            .accessibilityLabel(decision == .yes ? "Marked Yes" : "Marked No")
    }
}

private struct Filmstrip: View {
    let viewer: Viewer
    let decisions: Decisions
    let axis: Axis

    var body: some View {
        let isAcross = axis == .horizontal
        let layout = isAcross ? AnyLayout(HStackLayout(spacing: 4)) : AnyLayout(VStackLayout(spacing: 4))
        ScrollViewReader { reader in
            ScrollView(isAcross ? .horizontal : .vertical) {
                layout {
                    ForEach(Array(viewer.stack.photos.enumerated()), id: \.element.id) { index, photo in
                        Button { Touch.next(); viewer.select(index) } label: { frame(index, photo) }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Shot \(index + 1)")
                            .accessibilityValue(decisions[photo.id].name)
                            .accessibilityAddTraits(viewer.shots.contains(index) ? .isSelected : [])
                            .id(photo.id)
                    }
                }
                .padding(isAcross ? .horizontal : .vertical, 16)
            }
            .scrollIndicators(.hidden)
            .defaultScrollAnchor(.center, for: .alignment)
            .frame(width: isAcross ? nil : 56, height: isAcross ? 66 : nil)
            .onChange(of: viewer.photo.id, initial: true) { _, id in reader.scrollTo(id, anchor: .center) }
        }
        .padding(isAcross ? .top : .leading, 8)
    }

    private func frame(_ index: Int, _ photo: Photo) -> some View {
        let decision = decisions[photo.id]
        return LibraryImage(id: photo.id, size: .tile(200))
            .frame(width: 48, height: 60)
            .opacity(decision == .no ? 0.35 : 1)
            .overlay(alignment: .bottomTrailing) { if let decision { Mark(decision: decision).font(.footnote).padding(3) } }
            .clipShape(.rect(cornerRadius: 6))
            .overlay {
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(viewer.shot == index ? Color.louppeAccent : viewer.shots.contains(index) ? .secondary : .clear, lineWidth: 3)
            }
    }
}

/// A tap and a long press do different things here. Each is about the photo that was in view when the finger came down.
private struct DeleteButton: View {
    let id: String
    let tapped: (String) -> Void
    let held: (String) -> Void
    @State private var aimed: String?
    @State private var isPressed = false

    var body: some View {
        Label("Delete", systemImage: "trash").modifier(ViewerButtonLook())
            .onTapGesture { tapped(take()) }
            .onLongPressGesture(minimumDuration: 0.5, maximumDistance: 30) { held(take()) } onPressingChanged: { isPressed = $0; if $0 { aimed = id } }
            // What an earlier finger was about is nothing to the next one.
            .onChange(of: id) { if !isPressed { aimed = nil } }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Delete").accessibilityAddTraits(.isButton)
            .accessibilityAction { tapped(id) }
            .accessibilityAction(named: "Delete when I close") { held(id) }
    }

    private func take() -> String {
        defer { aimed = nil }
        return aimed ?? id
    }
}

private struct ViewerButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label.modifier(ViewerButtonLook()) }
}

private struct ViewerButtonLook: ViewModifier {
    @Environment(\.isEnabled) private var isEnabled

    func body(content: Content) -> some View {
        content.labelStyle(.iconOnly)
            .font(.system(size: 17, weight: .medium))
            .foregroundStyle(.white)
            .opacity(isEnabled ? 1 : 0.3)
            .frame(width: 44, height: 44)
            .contentShape(.circle)
            .glassEffect(.regular.interactive(isEnabled), in: .circle)
            .contentShape(.hoverEffect, .circle)
            .hoverEffect(isEnabled: isEnabled)
    }
}

private struct VerdictButton: ButtonStyle {
    /// As text on the plain button, and under white text when it is on.
    let color: Color
    let fill: Color
    let isOn: Bool
    var height: CGFloat = 54
    /// In the column at the side: as tall as there is room.
    var isTall = false
    /// Too narrow for the sign beside the word.
    var isNarrow = false

    /// A capsule, or a box with round corners where it is tall and wide.
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: isTall && !isNarrow ? 30 : 100) }

    func makeBody(configuration: Configuration) -> some View {
        Group { if isNarrow { configuration.label.labelStyle(SignAbove()) } else { configuration.label } }
            .font(isTall && !isNarrow ? .title3.weight(.semibold) : .headline)
            .foregroundStyle(isOn ? .white : color)
            .multilineTextAlignment(.center)
            .lineLimit(isNarrow ? 2 : 1).minimumScaleFactor(0.5)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: height, maxHeight: isTall ? .infinity : nil)
            .contentShape(shape)
            // Deep once the photo has the mark, and a hint of it before.
            .glassEffect(.regular.tint(fill.opacity(isOn ? 1 : 0.3)).interactive(), in: shape)
            .contentShape(.hoverEffect, shape)
            .hoverEffect()
    }
}

private struct SignAbove: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        VStack(spacing: 8) { configuration.icon; configuration.title }
    }
}
