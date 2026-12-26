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
    /// The stroke of a flow that is under way, on the strip or on the photo. It changes with every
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

    /// Goes on or back by so many photos and stops at either end. Returns how far it went.
    @discardableResult
    func walk(_ by: Int) -> Int {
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

    /// The next shot, skipping the one in the other pane, and going on to the next scene at the end.
    func step(_ by: Int) {
        var next = shot + by
        if isPair, next == shots[1 - active] { next += by }
        if stack.photos.indices.contains(next) { shots[active] = next } else if !isPair { move(by) }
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
    @Environment(PocketModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.verticalSizeClass) private var heightClass
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.scenePhase) private var phase
    @State private var viewer: Viewer
    @State private var zoom = SharedZoom()
    @State private var isShown = false
    @State private var pull: CGFloat = 0
    @State private var notice: String?
    @State private var flow = Flow.remembered
    @State private var preloader = Preloader()
    /// 1 while he goes forwards, -1 backwards: more is read ahead on that side.
    @State private var heading = 1
    /// What the drag on the photo is: a stroke of the flow, a push that marks, a drag through the shots of a stack,
    /// a pull down that closes, or nothing.
    private enum Drag { case none, unclear, stroke, push, scrub(Int), pull }
    @State private var dragging = Drag.none
    /// Lets the photos run on while the thumb rests at an end of the strip.
    @State private var running: Task<Void, Never>?
    /// The end of the list was felt and said in this touch.
    @State private var saidEnd = false
    @State private var fingers = FingerCount()
    @State private var presses = Presses()
    /// Where Yes and No stand in the window.
    @State private var places: [Decision: CGRect] = [:]
    /// What the system keeps free at the lower edge.
    @State private var edge: CGFloat = 0
    /// Zoomed in at all, and far enough to judge sharpness.
    @State private var isZoomed = false
    @State private var isClose = false
    private let scan: Scan
    private let close: (Stack, String?) -> Void

    init(scan: Scan, photo: String, close: @escaping (Stack, String?) -> Void) {
        self.scan = scan
        _viewer = State(initialValue: Viewer(scenes: scan.days.flatMap(\.stacks), photo: photo))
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
            .sensoryFeedback(.selection, trigger: flow == .buttons ? viewer.photo.id : "")
            .accessibilityAction(.escape) { leave() }
    }

    /// The screen, with what it reads and lets go of as the photo, the zoom and the flow change.
    private var watched: some View {
        screen
            .onChange(of: scan.days) {
                if !viewer.update(scan.days.flatMap(\.stacks)) { close(viewer.stack, nil) }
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
            .onDisappear {
                endStroke()
                preloader.stop()
                ImageLoader.shared.keepSharp([])
            }
            .onAppear {
                Touch.prepare()
                // A second finger ends a stroke without a mark, wherever it comes down.
                fingers.joined = { endStroke() }
                fingers.landed = { [presses] in presses.land($0, at: $1) }
                zoom.changed = { (isZoomed, isClose) = (zoom.isIn, zoom.isClose) }
            }
            .onChange(of: flow) {
                Flow.remembered = flow
                // Two at once belong to the buttons. The photo he acts on stays.
                if viewer.isPair { viewer.togglePair() }
                endStroke()
                pull = 0
            }
    }

    private var screen: some View {
        Group {
            switch (flow.hasRail, isLow) {
            case (true, true): lowFlow
            case (true, false): uprightFlow
            case (false, true): low
            case (false, false): upright
            }
        }
        .background { Color.surround.opacity(1 - Double(min(pull, 300)) / 500).ignoresSafeArea() }
        .background { keys }
        .background { FingerWatching(fingers: fingers) }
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

    private var upright: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                undoButton
                Spacer(minLength: 4)
                position
                Spacer(minLength: 4)
                flowSwitch; pairButton; stackMenu
            }
            .padding(.horizontal, 16).padding(.vertical, 8)
            // Beside the buttons of an iPad window that does not fill the screen.
            .containerCornerOffset(.leading, sizeToFit: true)
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            // One tree for both places of the buttons, so that a turned iPad keeps the zoom.
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    photoArea.overlay(alignment: .bottom) { zoomRail }
                    if viewer.stack.count > 1 { Filmstrip(viewer: viewer, decisions: model.decisions, axis: .horizontal) }
                }
                if isSideways {
                    controls
                        .frame(width: 76).frame(maxHeight: 460)
                        .padding(.leading, 14).padding(.trailing, 16).padding(.vertical, 12)
                        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                }
            }
            if !isSideways {
                controls
                    .frame(maxWidth: 520)
                    .padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 6)
                    .dynamicTypeSize(...DynamicTypeSize.accessibility2)
            }
        }
        .onGeometryChange(for: Bool.self) { $0.size.width > $0.size.height && $0.size.width >= 700 && $0.foldAcross == nil } action: { isSideways = $0 }
    }

    private var low: some View {
        HStack(spacing: 0) {
            photoArea.ignoresSafeArea(edges: .vertical).overlay(alignment: .bottom) { zoomRail }
            if viewer.stack.count > 1 { Filmstrip(viewer: viewer, decisions: model.decisions, axis: .vertical).ignoresSafeArea(edges: .vertical) }
            VStack(spacing: 8) {
                HStack { Spacer(); undoButton }
                position
                flowSwitch
                Spacer(minLength: 0)
                controls
                Spacer(minLength: 0)
                HStack { pairButton; Spacer(); stackMenu }
            }
            .frame(width: 128)
            // The side of a closed iPhone Duo has no safe area to keep them off the edge.
            .padding(.leading, 10).padding(.trailing, 12).padding(.vertical, 12)
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        }
    }

    /// Dial: the photo, the strip under the thumb, and one quiet row below it.
    /// Undo stands under the right thumb, and the counter under the middle of the strip.
    private var uprightFlow: some View {
        VStack(spacing: 0) {
            photoArea
            rail(under: Rail.under)
            HStack(spacing: 8) {
                flowSwitch
                Spacer(minLength: 4)
                if viewer.stack.count > 1 { stackMenu }
                undoButton
            }
            // The strip hears a thumb that comes down on the counter.
            .overlay { position.padding(.horizontal, 104).allowsHitTesting(false) }
            .padding(.horizontal, 16).padding(.bottom, 6)
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        }
    }

    private var lowFlow: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                photoArea
                rail().padding(.bottom, lift)
            }
            .ignoresSafeArea(edges: .top)
            VStack(spacing: 8) {
                HStack { Spacer(); flowSwitch }
                position
                Spacer(minLength: 0)
                HStack { if viewer.stack.count > 1 { stackMenu }; Spacer(); undoButton }
            }
            .frame(width: 128)
            // The side of a closed iPhone Duo has no safe area to keep them off the edge.
            .padding(.leading, 10).padding(.trailing, 12).padding(.vertical, 12)
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        }
    }

    private func rail(under: CGFloat = 0) -> some View {
        Rail(viewer: viewer, decisions: model.decisions, fingers: fingers, stroke: { stroke($0, onStrip: true) }, step: { walk($0) })
            .frame(height: Rail.height + under).padding(.bottom, -under)
    }

    /// A strip with nothing under it stands just high enough for the shortest push down from its
    /// lowest part. The bar of the system at the edge takes most of that.
    private var lift: CGFloat { max(0, FlowTouch.leastRoom - edge) }

    /// With Buttons a zoomed photo takes the drags for itself, and without stacks there is no
    /// filmstrip to tap either. The strip comes over the photo for as long as he is zoomed in.
    private var showsZoomRail: Bool { flow == .buttons && isZoomed && !scan.isGrouped }

    /// The buttons stand under it, or at its side.
    private var zoomLift: CGFloat { isLow || isSideways ? lift : 0 }

    @ViewBuilder private var zoomRail: some View {
        if showsZoomRail { rail().padding(.bottom, zoomLift).background(Color.surround.opacity(0.85)) }
    }

    private var photoArea: some View {
        panes
            .modifier(AboveFold())
            .offset(y: pull)
            .scaleEffect(1 - min(pull, 300) / 1500)
            .overlay(alignment: .bottomTrailing) {
                // What is marked is always in sight, beside the thumb.
                if flow.hasRail, let decision { Mark(decision: decision, font: .system(size: 40)).padding(12).allowsHitTesting(false).accessibilityHidden(true) }
            }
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
            .overlay(alignment: .bottom) {
                Notices(text: $notice).padding(.bottom, showsZoomRail ? Rail.height + zoomLift + 8 : 8)
            }
    }

    // MARK: Parts

    private var undoButton: some View {
        Button("Undo", systemImage: "arrow.uturn.backward", action: undo)
            .buttonStyle(ViewerButton())
            .disabled(!model.decisions.canUndo(in: scan.ids))
    }

    /// Only with grouping on: a photo that stands alone has no second shot to show.
    @ViewBuilder private var pairButton: some View {
        if scan.isGrouped {
            Button(viewer.isPair ? "One" : "Two at once", systemImage: viewer.isPair ? "rectangle" : "rectangle.split.2x1") {
                withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) { viewer.togglePair() }
            }
            .buttonStyle(ViewerButton())
            .disabled(viewer.stack.count < 2)
        }
    }

    /// Changes the way to sort at any moment. The photo in view stays.
    private var flowSwitch: some View {
        Menu {
            Picker("Way to Sort", selection: $flow) {
                ForEach(Flow.allCases) { Label($0.name, systemImage: $0.symbol).tag($0) }
            }
        } label: {
            Label("Way to sort, \(flow.name)", systemImage: flow.symbol)
        }
        .buttonStyle(ViewerButton())
        .accessibilityIdentifier("flow")
    }

    private var position: some View {
        VStack(spacing: 1) {
            if flow.hasRail || !scan.isGrouped {
                Text("\(viewer.place + 1) of \(viewer.count)").font(.headline).monospacedDigit()
            } else if viewer.stack.count > 1 {
                Text("\(viewer.shot + 1) of \(viewer.stack.count)").font(.headline).monospacedDigit()
            }
            // A narrow phone with all five buttons, and the largest text, leave room for the time only.
            // The day stands above the grid.
            ViewThatFits(in: .horizontal) {
                if !textSize.isAccessibilitySize { Text(viewer.photo.when(.dateTime.day().month().hour().minute())) }
                Text(viewer.photo.when(.dateTime.hour().minute()))
            }
            .font(viewer.stack.count > 1 || flow.hasRail || !scan.isGrouped ? .caption : .headline)
            .foregroundStyle(viewer.stack.count > 1 || flow.hasRail || !scan.isGrouped ? Color.quiet : .white)
            PhotoStatus(id: viewer.photo.id).font(.caption).foregroundStyle(Color.quiet)
        }
        .foregroundStyle(.white)
        .lineLimit(1).minimumScaleFactor(0.6)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("position")
    }

    /// Mends a stack that holds too much or too little.
    /// Only with grouping on: without it there is nothing to split or join.
    @ViewBuilder private var stackMenu: some View {
        if scan.isGrouped { stackChoices }
    }

    private var stackChoices: some View {
        Menu("Stack", systemImage: "square.stack") {
            if viewer.stack.shotCount > 1 {
                Section {
                    Button("Take This Shot Out", systemImage: "rectangle.portrait.and.arrow.right") { takeOut() }
                    if viewer.stack.start(of: viewer.shot) > 0 { Button("Split Before This Shot", systemImage: "square.split.1x2") { split() } }
                }
            }
            Section {
                if viewer.scene > 0 { Button("Join with Previous Scene", systemImage: "arrow.up") { join(-1) } }
                if viewer.scene + 1 < viewer.scenes.count { Button("Join with Next Scene", systemImage: "arrow.down") { join(1) } }
            }
            if viewer.stack.count > 1 {
                Section {
                    Button("Mark All \(viewer.stack.count) Shots No", systemImage: "xmark") { model.change { $0.mark(ids, .no) } }
                    if !model.decisions.marked(in: Set(ids)).isEmpty { Button("Clear the Marks in This Stack", systemImage: "eraser") { clearStack() } }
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
        return ZoomPane(photo: photo, edits: PhotoEdits.shared.count[photo.id, default: 0], zoom: zoom, drag: { drag($0, in: index) }, tap: { viewer.active = index }, mark: model.decisions[photo.id], actions: [
            // Of two at once, VoiceOver acts on the one it stands on.
            ("Yes", { viewer.active = index; answer(.yes) }), ("No", { viewer.active = index; answer(.no) }),
            ("Next photo", { viewer.active = index; say(1) }), ("Previous photo", { viewer.active = index; say(-1) }), ("Undo", { undo() }), ("Back to Grid", { leave() }),
        ])
            .overlay(alignment: .bottomTrailing) {
                if viewer.isPair, let decision = model.decisions[photo.id] { Mark(decision: decision).padding(10) }
            }
            .overlay { if photo.isVideo { play(photo) } }
            .overlay {
                if viewer.isPair, viewer.active == index { Rectangle().strokeBorder(Color.louppeAccent, lineWidth: 3).allowsHitTesting(false) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Play stands in the middle with Buttons. With Dial it stands in a lower corner of the
    /// picture, so that a swipe can begin in the middle.
    private func play(_ photo: Photo) -> some View {
        GeometryReader { space in
            let size = space.size, ratio = photo.aspectRatio
            let picture = size.width > size.height * ratio ? CGSize(width: size.height * ratio, height: size.height) : CGSize(width: size.width, height: size.width / ratio)
            VideoButton(photo: photo).id(photo.id)
                .padding(flow.hasRail ? 12 : 0)
                .frame(width: picture.width, height: picture.height, alignment: flow.hasRail ? .bottomLeading : .center)
                .frame(width: size.width, height: size.height)
        }
    }

    @ViewBuilder private var controls: some View {
        let isStack = flow.offersOnlyThis(shots: viewer.stack.count)
        if isLow {
            VStack(spacing: 8) { yes; no; if isStack { onlyThis } }
        } else if isSideways {
            VStack(spacing: 12) { yes; no; if isStack { onlyThis } }
        } else if textSize.isAccessibilitySize {
            VStack(spacing: 8) { HStack(spacing: 8) { no; yes }; if isStack { onlyThis } }
        } else {
            HStack(spacing: 12) { no; yes; if isStack { onlyThis } }
        }
    }

    private var no: some View {
        Button("No", systemImage: "xmark") { if presses.isAbout(viewer.photo.id, at: places[.no] ?? .null) { answer(.no) } }
            .buttonStyle(VerdictButton(color: .no, fill: .noFill, isOn: clears(.no), height: isLow ? 46 : 54, isTall: isSideways && !isLow))
            .accessibilityAddTraits(clears(.no) ? .isSelected : [])
            // VoiceOver presses without a finger.
            .accessibilityAction { answer(.no) }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { places[.no] = $0 }
    }

    private var yes: some View {
        Button("Yes", systemImage: "checkmark") { if presses.isAbout(viewer.photo.id, at: places[.yes] ?? .null) { answer(.yes) } }
            .buttonStyle(VerdictButton(color: .yes, fill: .yesFill, isOn: clears(.yes), height: isLow ? 46 : 54, isTall: isSideways && !isLow))
            .accessibilityAddTraits(clears(.yes) ? .isSelected : [])
            .accessibilityAction { answer(.yes) }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { places[.yes] = $0 }
    }

    private var onlyThis: some View {
        Button("Only This") { keepOnly() }
            .buttonStyle(VerdictButton(color: .yes, fill: .yesFill, isOn: false, height: isLow ? 46 : 54, isTall: isSideways && !isLow))
            .accessibilityHint("Marks this shot Yes and the others you have looked at No, and returns to the grid")
    }

    // MARK: Flows

    /// Goes on or back through all the photos, in place. An end is felt and said, once in a touch.
    @discardableResult
    private func walk(_ by: Int) -> Int {
        guard by != 0 else { return 0 }
        let moved = viewer.walk(by)
        if moved != 0 {
            heading = by > 0 ? 1 : -1
            // What was said belonged to the photo before.
            notice = nil
            if flow.hasRail { Touch.next() }
        }
        if moved != by, viewer.stroke == nil || !saidEnd {
            saidEnd = true
            Touch.end()
            notice = by > 0 ? "Last photo" : "First photo"
        }
        return moved
    }

    /// VoiceOver went on or back by an action of the photo, and hears which photo came.
    private func say(_ by: Int, after words: String = "") {
        guard walk(by) != 0 else { return }
        AccessibilityNotification.Announcement("\(words)\(viewer.place + 1) of \(viewer.count), \(decision.name)").post()
    }

    /// Whether this mark takes the photo's own away. Of a pair with one file marked so, it marks the other,
    /// so its button is not lit.
    private func clears(_ decision: Decision) -> Bool { model.decisions.isWhole(viewer.photo.id, decision) }

    /// Yes or No from a button, a key or VoiceOver. With Buttons the next photo comes, in its stack first
    /// and then in the next one. The last photo stays and says so.
    private func answer(_ decision: Decision) {
        let goesOn = flow.goesOn(clears: clears(decision), isPair: viewer.isPair)
        mark(decision)
        if goesOn { say(1, after: decision == .yes ? "Marked Yes. " : "Marked No. ") }
    }

    /// Yes or No for the photo in view. The same mark again takes it away.
    private func mark(_ decision: Decision) {
        let id = viewer.photo.id, clears = clears(decision)
        model.change { $0.toggle(id, decision) }
        guard flow.hasRail else { return }
        if clears { Touch.cleared() } else if decision == .yes { Touch.yes() } else { Touch.no() }
        AccessibilityNotification.Announcement(clears ? "Unmarked" : decision == .yes ? "Marked Yes" : "Marked No").post()
    }

    /// One finger on the strip or on the photo: sideways flicks. On the strip up or down decides, and lifting marks.
    private func stroke(_ event: Stroke, onStrip: Bool) {
        switch event {
        case .began(let point, let width, let room):
            endStroke()
            // A stroke belongs to one finger. With another one down it is something else, such as a pinch.
            guard fingers.down <= 1 else { return }
            (notice, saidEnd) = (nil, false)
            Touch.prepare()
            viewer.aim(onStrip ? .onStrip(at: point, room: room) : .onPhoto(at: point))
            guard width > 0 else { return }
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
            if by != 0 {
                let moved = walk(by)
                if moved != by { touch.blocked(by - moved) }
            }
            if touch.verdict != nil, touch.verdict != armed { Touch.armed() }
            viewer.aim(touch)
        case .ended(let tap):
            running?.cancel()
            let wasResting = viewer.stroke?.isResting == true
            if let verdict = viewer.lift() { mark(verdict) } else if let tap, wasResting { walk(tap) }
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
    }

    /// Reads the pictures around the photo in view, and keeps the large ones while he looks closely.
    private func aim() {
        preloader.aim(at: viewer.place, in: viewer.ids, heading: heading)
        ImageLoader.shared.keepSharp(isClose && !zoom.isAway ? viewer.closeUp(heading: heading) : [])
    }

    // MARK: Actions

    private func leave() { leave(saying: nil) }

    private func leave(saying words: String?) {
        let last = viewer.stack
        withAnimation(.easeIn(duration: 0.14)) { isShown = false } completion: { close(last, words) }
    }

    private func keepOnly() {
        model.saw(viewer.photo.id)
        model.change { $0.keepOnly(viewer.photo.id, of: ids, seen: model.seen) }
        let open = ids.count { model.decisions[$0] == nil }
        leave(saying: open == 0 ? nil : open == 1 ? "1 shot you have not looked at stays unmarked" : "\(open) shots you have not looked at stay unmarked")
    }

    private func undo() {
        guard let undone = model.undo(in: scan.ids) else { return }
        notice = undone.text
        // The marks too, or a photo that the filter hid again would be missing from the list.
        scan.take(model.decisions)
        let scenes = scan.days.flatMap(\.stacks)
        // Go where the change is, unless it is in view already.
        let isInView = viewer.shots.contains { undone.ids.contains(viewer.stack.photos[$0].id) }
        let target = isInView ? nil : undone.ids.first { id in scenes.contains { $0.photos.contains { $0.id == id } } }
        viewer.update(scenes, showing: target)
    }

    private func regroup(_ lists: [[Photo]], as act: Decisions.Act, showing id: String, saying words: String) {
        model.change { $0.group(lists.map { $0.map(\.id) }, as: act) }
        scan.take(model.decisions)
        viewer.update(scan.days.flatMap(\.stacks), showing: id)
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
        regroup([rest, taken], as: .split, showing: rest[min(shot, rest.count - 1)].id, saying: "Shot \(shot + 1) now stands alone")
    }

    private func split() {
        let photos = viewer.stack.photos, shot = viewer.stack.start(of: viewer.shot)
        regroup([Array(photos[..<shot]), Array(photos[shot...])], as: .split, showing: photos[shot].id, saying: "Split into \(shot) and \(photos.count - shot)")
    }

    private func join(_ by: Int) {
        let photos = (viewer.stack.photos + viewer.scenes[viewer.scene + by].photos).sorted { $0.date < $1.date }
        regroup([photos], as: .join, showing: viewer.photo.id, saying: "\(photos.count) shots in one stack")
    }

    /// Up or down on the photo. Just above the strip of Dial the thumb means the strip and marks.
    /// Higher up it pulls the photo down, which closes the viewer.
    private func push(from down: CGPoint, in pan: UIPanGestureRecognizer) {
        guard let view = pan.view, flow.hasRail, down.y > view.bounds.height - min(160, view.bounds.height / 4) else { return dragging = .pull }
        dragging = .push
        let room = view.window.map { $0.bounds.maxY - view.convert(down, to: $0).y } ?? .infinity
        stroke(.began(down, width: 0, room: room), onStrip: true)
    }

    /// A drag on a photo that is not zoomed in. Sideways goes through the photos and never marks.
    /// With stacks, Buttons goes sideways through the shots of the stack, as the hold in the grid
    /// does. Down closes the viewer.
    private func drag(_ pan: UIPanGestureRecognizer, in index: Int) {
        let moved = pan.translation(in: pan.view), point = pan.location(in: pan.view), speed = pan.velocity(in: pan.view)
        if pan.state == .began {
            viewer.active = index
            // The other finger is on the strip, or this is a pinch.
            dragging = fingers.down > 1 ? .none : .unclear
        }
        // By the way the finger has gone since it came down. The speed a drag reports as it begins is not to be trusted.
        let down = (pan.view as? PaneView)?.touchDown ?? CGPoint(x: point.x - moved.x, y: point.y - moved.y)
        let across = abs(point.x - down.x), along = abs(point.y - down.y)
        if case .unclear = dragging, pan.state == .ended || across > 1.4 * along || along >= across || across > FlowTouch.doubt {
            if along >= across {
                push(from: down, in: pan)
            } else if flow.swipesPhoto(isGrouped: scan.isGrouped) {
                dragging = .stroke
                stroke(.began(down, width: 0, room: .infinity), onStrip: false)
            } else {
                dragging = .scrub(viewer.shot)
            }
        }
        // A thumb that swung aside as it set off, and then went down: he is leaving.
        if case .stroke = dragging, viewer.stroke?.offset == 0, point.y - down.y > FlowTouch.doubt, along > 1.5 * across {
            endStroke()
            push(from: down, in: pan)
        }
        switch dragging {
        case .stroke, .push:
            switch pan.state {
            case .began, .changed: stroke(.moved(point, speed: (pan.view as? PaneView)?.speed, time: nil), onStrip: false)
            case .ended: stroke(.ended(tap: nil), onStrip: false)
            default: stroke(.cancelled, onStrip: false)
            }
        case .scrub(let start):
            if pan.state == .changed, viewer.stack.count > 1 {
                let step = min(48, max(12, (pan.view?.bounds.width ?? 400) * 0.8 / CGFloat(viewer.stack.count)))
                let wanted = max(0, min(viewer.stack.count - 1, start - Int((moved.x / step).rounded(.towardZero))))
                if wanted != viewer.shot, !viewer.isPair || wanted != viewer.shots[1 - viewer.active] { viewer.select(wanted) }
            } else if pan.state == .ended {
                // A lone photo, or the end of a stack: the swipe goes on to the next scene.
                let isAtEnd = moved.x < 0 ? start == viewer.stack.count - 1 : start == 0
                if abs(moved.x) > 60, isAtEnd, !viewer.isPair { viewer.move(moved.x < 0 ? 1 : -1) }
            }
        case .pull:
            switch pan.state {
            case .began, .changed: pull = max(0, moved.y)
            case .ended where pull > 90 || (pull > 24 && speed.y > 600): leave()
            default: withAnimation(.snappy) { pull = 0 }
            }
        case .none, .unclear:
            break
        }
        if pan.state != .began, pan.state != .changed { dragging = .none }
    }

    private var keys: some View {
        // Return is "Only This" only where that button stands: on a photo alone it would mark it and leave.
        let onlyThis = flow.offersOnlyThis(shots: viewer.stack.count) ? [Key("Only This", "\r") { keepOnly() }] : []
        return KeyCommands(isEnabled: true, keys: onlyThis + [
            // Held down, they would mark photos that he has not looked at.
            Key("Yes", "f", repeats: false) { answer(.yes) },
            Key("No", "d", repeats: false) { answer(.no) },
            Key("Two at Once", "s") { if flow == .buttons { viewer.togglePair() } },
            Key("Previous Shot", UIKeyCommand.inputLeftArrow) { if viewer.isPair { viewer.step(-1) } else { walk(-1) } },
            Key("Next Shot", UIKeyCommand.inputRightArrow) { if viewer.isPair { viewer.step(1) } else { walk(1) } },
            Key("Previous Scene", UIKeyCommand.inputUpArrow) { viewer.move(-1) },
            Key("Next Scene", UIKeyCommand.inputDownArrow) { viewer.move(1) },
            Key("Undo", "z") { undo() },
            Key("Undo", "z", .command) { undo() },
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
                        Button { viewer.select(index) } label: { frame(index, photo) }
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

private struct ViewerButton: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.labelStyle(.iconOnly)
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
    /// In the column at the side: as tall as there is room, with the sign above the word.
    var isTall = false

    func makeBody(configuration: Configuration) -> some View {
        Group { if isTall { configuration.label.labelStyle(SignAbove()) } else { configuration.label } }
            .font(.headline)
            .foregroundStyle(isOn ? .white : color)
            .multilineTextAlignment(.center)
            .lineLimit(isTall ? 2 : 1).minimumScaleFactor(0.5)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: height, maxHeight: isTall ? .infinity : nil)
            .background(isOn ? fill : Color(white: 0.18), in: .capsule)
            .contentShape(.capsule)
            .contentShape(.hoverEffect, .capsule)
            .hoverEffect()
            .opacity(configuration.isPressed ? 0.6 : 1)
    }
}

private struct SignAbove: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        VStack(spacing: 8) { configuration.icon; configuration.title }
    }
}
