import SwiftUI

/// Where the viewer is: which scene, and which shot of it.
@MainActor @Observable
final class Viewer {
    private(set) var scenes: [Stack]
    private(set) var scene: Int
    private(set) var shot: Int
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
    /// Where each photo lies on the wheel, counted in photos: a pause while taking them leaves a gap, and a night a wider one.
    @ObservationIgnored private var lies: [Double] = []
    /// The way he goes through the photos, 1 to the newer ones and -1 to the older ones, and the photo that tells it:
    /// the last one marked, or before the first mark the one he opened.
    @ObservationIgnored private(set) var way = 1
    @ObservationIgnored private var before = ""

    init(scenes: [Stack], scene: Int, shot: Int) {
        self.scenes = scenes
        self.scene = scene
        self.shot = shot
        line()
        begin()
    }

    init(scenes: [Stack], photo: String) {
        self.scenes = scenes
        let scene = scenes.firstIndex { $0.photos.contains { $0.id == photo } } ?? 0
        self.scene = scene
        shot = scenes[scene].photos.firstIndex { $0.id == photo } ?? 0
        line()
        begin()
    }

    /// From the newest photo there is only the way back.
    private func begin() {
        before = photo.id
        if place > 0, place == count - 1 { way = -1 }
    }

    /// The photo in view got a mark: Yes and No go on away from the one before. Going back and forth between two
    /// photos to compare them turns nothing round.
    func marked() {
        if let last = ids.firstIndex(of: before), last != place { way = place > last ? 1 : -1 }
        before = photo.id
    }

    /// Undo came back to the photo in view, and the way stays as it was.
    func cameBack() { before = photo.id }

    private func line() {
        ids = scenes.flatMap { $0.photos.map(\.id) }
        var next = 0
        starts = scenes.map { stack in defer { next += stack.count }; return next }
        var before: Date?, gaps = 0.0
        lies = scenes.flatMap(\.photos).enumerated().map { index, photo in
            let pause = before.map { abs(photo.date.timeIntervalSince($0)) } ?? 0
            before = photo.date
            gaps += pause > 5 * 3600 ? 1.6 : pause > 5 * 60 ? 0.7 : 0
            return Double(index) + gaps
        }
    }

    func lie(_ place: Int) -> Double { lies[place] }
    /// The same for a place between two photos.
    func lie(_ place: Double) -> Double {
        let low = max(0, min(count - 1, Int(place.rounded(.down)))), high = min(count - 1, low + 1)
        return high == low ? lies[low] + place - Double(low) : lies[low] + (lies[high] - lies[low]) * (place - Double(low))
    }
    /// The photo in view was taken a while after the one before.
    var opens: Bool { place > 0 && lies[place] - lies[place - 1] > 1.1 }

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

    /// While he looks closely: the photo in view and the ones beside it, the one he is heading for first.
    func closeUp(heading: Int) -> [String] {
        let way = heading < 0 ? -1 : 1
        return [photo.id] + [place + way, place - way].filter { ids.indices.contains($0) }.map { ids[$0] }
    }

    var count: Int { ids.count }
    /// The place of the photo in view among all photos.
    var place: Int { starts[scene] + shot }
    func id(at place: Int) -> String { ids[place] }

    /// Shows the photo at a place among all photos.
    func go(to place: Int) {
        guard ids.indices.contains(place) else { return }
        // The last scene that begins at or before the place.
        var low = 0, high = starts.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if starts[middle] <= place { low = middle } else { high = middle - 1 }
        }
        scene = low
        shot = place - starts[low]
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
        let target = wanted ?? photo.id, date = photo.date
        func find(_ id: String) -> (scene: Int, shot: Int)? {
            for (index, stack) in scenes.enumerated() {
                if let shot = stack.photos.firstIndex(where: { $0.id == id }) { return (index, shot) }
            }
            return nil
        }
        // A photo deleted in Photos gives way to the next one taken.
        let place = find(target) ?? (scenes.firstIndex { $0.date >= date } ?? scenes.count - 1, 0)
        self.scenes = scenes
        line()
        (scene, shot) = (place.scene, place.shot)
        return true
    }

    var stack: Stack { scenes[scene] }
    var photo: Photo { stack.photos[shot] }

    func move(_ by: Int) {
        guard scenes.indices.contains(scene + by) else { return }
        scene += by
        shot = by > 0 ? 0 : stack.count - 1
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
    @State private var clip = Clip()
    @State private var isShown = false
    @State private var notice: String?
    @State private var preloader = Preloader()
    /// 1 while he goes forwards, -1 backwards: more is read ahead on that side.
    @State private var heading: Int
    /// Lets the photos run on while the thumb rests at an end of the strip.
    @State private var running: Task<Void, Never>?
    /// The end of the list was felt and said in this touch.
    @State private var saidEnd = false
    @State private var thumb = ThumbTouch(fingers: FingerCount())
    /// A trackpad or a mouse beside an iPad.
    @State private var scroll = ScrollTouch()
    @State private var presses = Presses()
    @State private var spin: Spin
    /// When an arrow key last came, and when it last led to another photo.
    @State private var pace = (key: ContinuousClock.now, step: ContinuousClock.now)
    /// The finger that is down stopped the wheel.
    @State private var caught = false
    /// Where Yes and No stand in the window.
    @State private var places: [Decision: CGRect] = [:]
    /// Zoomed in far enough to judge sharpness.
    @State private var isClose = false
    private let scan: Scan
    /// Carries the photo here from its tile and back, and holds it under a finger that pulls it down.
    private let flight: Flight
    private let close: (Stack) -> Void

    init(scan: Scan, viewer: Viewer, flight: Flight, close: @escaping (Stack) -> Void) {
        (self.scan, self.flight) = (scan, flight)
        _viewer = State(initialValue: viewer)
        _heading = State(initialValue: viewer.way)
        _spin = State(initialValue: Spin(at: viewer.place))
        self.close = close
    }

    private var decision: Decision? { model.decisions[viewer.photo.id] }
    /// A phone on its side: the photo takes the whole height, and everything else stands beside it.
    private var isLow: Bool { heightClass == .compact }
    /// An iPad or an open iPhone Duo held sideways: the buttons stand at the right edge, where the
    /// thumb is, and the photo takes their rows. A Duo that stands half open keeps them below the fold.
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
            .background { TurnWatching { endStroke(); flight.rest() } }
            // The thumb works at the lower edge: a push down there is not a swipe for the system.
            .defersSystemGestures(on: .bottom)
            .accessibilityAction(.escape) { leave() }
    }

    /// The screen, with what it reads and lets go of as the photo and the zoom change.
    private var watched: some View {
        screen
            .says($notice)
            .onChange(of: scan.stacks) {
                // A viewer that is closing stays on its photo. The filter may take that one out of the grid at
                // this moment, and going on to another would bring the viewer back into sight.
                guard isShown else { return }
                if !viewer.update(scan.stacks) { close(viewer.stack) }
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
            // A photo that comes while the one before is still on its way stands in its place at once.
            .onChange(of: viewer.photo.id) { if isShown { flight.comeToRest() } }
            // After a moment on one photo. A run through many of them never gets here.
            .task(id: viewer.photo.id) {
                try? await Task.sleep(for: .milliseconds(400))
                if !Task.isCancelled, isShown { flight.rested(on: viewer.stack.id) }
            }
            .onChange(of: viewer.ids) {
                // A scroll counts its photos from where it began, and a wheel that runs on knows where it will stop.
                if scroll.halt() || spin.isCoasting { stop() }
                aim()
            }
            .onChange(of: viewer.place) { _, place in
                // A step that did not come from the wheel turns it.
                if !spin.isHeld, !spin.isCoasting || place != Int(spin.at.rounded()) { spin.go(to: place) }
            }
            .onChange(of: isClose) { aim() }
            // A card that came back, or a photo edited in Photos: what could not be read is asked for again.
            .onChange(of: PhotoEdits.shared.count) { aim() }
            .onDisappear {
                endStroke()
                clip.end()
                preloader.stop()
                ImageLoader.shared.keepSharp([])
                // These hold the state of this screen, which holds them. Left in place, no viewer would ever be let go.
                (thumb.fingers.joined, thumb.fingers.landed, thumb.stroke) = ({}, { _, _ in }, { _ in })
                (spin.passed, spin.bumped, zoom.changed) = ({ _ in }, { _ in }, {})
                (scroll.mayTurn, scroll.stand, scroll.turned) = ({ _ in false }, { (0, 1) }, { _ in })
                (scroll.bumped, scroll.rested, scroll.stepped) = ({ _ in }, {}, { _ in })
            }
            .onAppear {
                Touch.prepare()
                // A second finger ends a stroke without a mark, wherever it comes down.
                thumb.fingers.joined = { endStroke() }
                // Before anything else, so that a press is about the photo at which the wheel stopped.
                thumb.fingers.landed = { [presses] in caught = isRunningOn; presses.land($0, at: $1, onWheel: caught); stop() }
                spin.passed = { walk($0 - viewer.place) }
                spin.bumped = { walk($0) }
                thumb.stroke = { stroke($0) }
                // Zoomed in, a scroll over the photo moves the photo.
                scroll.mayTurn = { isShown && viewer.stroke == nil && ($0 || !zoom.isIn) }
                scroll.stand = { (viewer.place, viewer.count) }
                scroll.turned = { turn(to: $0) }
                scroll.bumped = { walk($0) }
                scroll.rested = { stop() }
                scroll.stepped = { stop(); walk($0) }
                zoom.changed = { isClose = zoom.isClose }
            }
    }

    private var screen: some View {
        Group { if isLow { low } else { upright } }
        // The black around the photo hears the thumb as the photo does. Buttons and the strip lie over it.
        .background { ThumbArea(place: .photo).ignoresSafeArea() }
        .background { Color.surround.ignoresSafeArea() }
        .background { keys }
        .background { FingerWatching(fingers: thumb.fingers, thumb: thumb) }
        .background { ScrollWatching(touch: scroll) }
        #if DEBUG
        .background { if FlickClock.isOn { TouchWatching() } }
        #endif
        .preferredColorScheme(.dark)
        .environment(\.colorScheme, .dark)
        .tint(.louppeAccent)
        // The black and the buttons come while the photo grows out of its tile. With Reduce Motion the photo comes with them.
        .opacity(isShown ? 1 : 0)
        // The black is whole about when the photo stands, and only then the photo of the viewer takes over.
        .onAppear { withAnimation(.easeOut(duration: 0.15)) { isShown = true } completion: { flight.covered() } }
    }

    /// The photo, the strip under it, and one row for the thumbs. Over the black at the top, the way back is at the
    /// left and what can be done with the photo at the right, as in the grid. On an iPad on its side all but the way
    /// back stand in a column at the right, and the photo takes the rest of the screen.
    private var upright: some View {
        VStack(spacing: 0) {
            if !isSideways {
                HStack(spacing: 8) {
                    backButton
                    ZStack { if let notice = model.telling(notice) { NoticeText(text: notice) } }.frame(maxWidth: .infinity)
                    undoButton
                    shareButton
                    deleteButton
                }
                .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 8)
                // Beside the buttons of an iPad window that does not fill the screen.
                .containerCornerOffset(.leading, sizeToFit: true)
                .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            }
            // One tree for both places of the buttons, so that a turned iPad keeps the zoom.
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    photoArea.ignoresSafeArea(edges: isSideways ? .top : [])
                    rail.padding(.bottom, isSideways ? Self.lift : 0)
                }
                .ignoresSafeArea(edges: isSideways ? .bottom : [])
                .overlay(alignment: .topLeading) { if isSideways { cornerBack } }
                if isSideways { column }
            }
            if !isSideways {
                controls
                    .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 6)
                    .dynamicTypeSize(...DynamicTypeSize.accessibility2)
            }
        }
        .onGeometryChange(for: Bool.self) { $0.size.width > $0.size.height && $0.size.width >= 700 && $0.foldAcross == nil } action: { isSideways = $0 }
        // The clock would lie on the photo.
        .statusBarHidden(isSideways)
    }

    /// Narrow, since every point of it is taken from the photo.
    private var column: some View {
        VStack(spacing: 0) {
            position.padding(.bottom, 12)
            VStack(spacing: 8) { undoButton; shareButton; deleteButton }
            Spacer(minLength: 16)
            VStack(spacing: 12) { yes; no }.frame(width: 76).frame(maxHeight: 460).layoutPriority(1)
            Spacer(minLength: 0)
        }
        .frame(width: 98)
        .padding(.leading, 4).padding(.trailing, 4).padding(.top, 16).padding(.bottom, 12)
        .ignoresSafeArea(edges: .top)
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }

    /// A phone on its side: all buttons stand at the right, under one thumb, and the strip runs along the lower edge
    /// from one side to the other.
    private var low: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                photoArea.ignoresSafeArea(edges: .top).overlay(alignment: .topLeading) { cornerBack }
                VStack(spacing: 8) {
                    position
                    HStack(spacing: 8) { undoButton; shareButton; deleteButton }
                    yes; no
                }
                .frame(width: 148)
                // The side of a closed iPhone Duo has no safe area to keep them off the edge.
                .padding(.leading, 10).padding(.trailing, 12).padding(.top, 12).padding(.bottom, 4)
                .dynamicTypeSize(...DynamicTypeSize.xxLarge)
            }
            Rail(viewer: viewer, decisions: model.decisions, spin: spin) { walk($0) }
                .ignoresSafeArea(edges: .horizontal)
                .padding(.bottom, Self.lift)
        }
        .ignoresSafeArea(edges: .bottom)
    }

    private var rail: some View { Rail(viewer: viewer, decisions: model.decisions, spin: spin) { walk($0) } }

    /// How far above the edge a strip with nothing under it stands. With less room a push down gets so short that
    /// a slanted slide marks No.
    private static let lift: CGFloat = 14

    private var photoArea: some View {
        pane
            .modifier(AboveFold())
            .overlay {
                ZStack {
                    if let leaning = viewer.leaning {
                        // High up for either verdict, where a thumb that works low never covers it.
                        VerdictSign(verdict: leaning, isArmed: viewer.verdict != nil, clears: clears(leaning))
                            .frame(maxHeight: .infinity, alignment: .top)
                            .padding(.top, 48)
                    }
                }
                .animation(.easeOut(duration: 0.12), value: viewer.leaning)
                .allowsHitTesting(false)
            }
            .overlay {
                ZStack {
                    if let verdict = viewer.verdict {
                        Rectangle().strokeBorder(clears(verdict) ? Color(white: 0.6) : verdict == .yes ? Color.yes : .no, lineWidth: 5)
                    }
                }
                .animation(.easeOut(duration: 0.12), value: viewer.verdict)
                .allowsHitTesting(false)
            }
            // On its side the screen has no row above the photo. A few words stand in place of the date, and only a
            // long message over the photo.
            .overlay(alignment: .top) { if isSideways || isLow, !isBrief, let notice = model.telling(notice) { NoticeText(text: notice).padding(.horizontal, 12).padding(.vertical, 6).background(.black.opacity(0.6), in: .capsule).padding(.top, 20).padding(.horizontal, 76) } }
    }

    // MARK: Parts

    private var backButton: some View {
        Button("Back", systemImage: "chevron.backward") { leave() }.buttonStyle(ViewerButton())
    }

    /// On the photo, where a screen on its side has no row above it.
    private var cornerBack: some View {
        backButton.padding(.leading, isLow ? 0 : 16).padding(.top, 12)
            // Beside the buttons of an iPad window that does not fill the screen.
            .containerCornerOffset(.leading, sizeToFit: true)
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }

    private var undoButton: some View {
        Button("Undo", systemImage: "arrow.uturn.backward", action: undo)
            .buttonStyle(ViewerButton())
            .disabled(!canUndo)
    }

    private var canUndo: Bool { !scan.dropped.isEmpty || model.decisions.canUndo(in: scan.ids) }

    private var shareButton: some View { ShareButton(count: 1, action: share).buttonStyle(ViewerButton()) }

    private func share() { model.share([viewer.photo.id], from: .viewer) }

    /// Nothing on a card is ever deleted.
    @ViewBuilder private var deleteButton: some View {
        if scan.source.card == nil { DeleteButton(id: viewer.photo.id, isCatch: { presses.isCatch }, tapped: { delete($0) }, held: { drop($0) }).disabled(scan.isDeleting) }
    }

    private var isBrief: Bool { model.telling(notice).map { $0.count <= 28 } == true }

    private var position: some View {
        VStack(spacing: 1) {
            Text("\(viewer.place + 1) of \(viewer.count)").font(.headline).monospacedDigit().foregroundStyle(.white)
            if isSideways || isLow, isBrief, let notice = model.telling(notice) {
                // As high as the date.
                Text(isLow ? " " : " \n ").lineLimit(2).frame(maxWidth: .infinity).overlay { NoticeText(text: notice) }
            } else if isSideways, !isLow {
                Text(viewer.photo.writtenDay)
                Text(viewer.photo.when(.dateTime.hour().minute()))
            } else {
                // A narrow phone and the largest text leave room for the time only.
                // The day stands above the grid.
                ViewThatFits(in: .horizontal) {
                    if !textSize.isAccessibilitySize { Text("\(viewer.photo.writtenDay), \(viewer.photo.when(.dateTime.hour().minute()))") }
                    Text(viewer.photo.when(.dateTime.hour().minute()))
                }
            }
            PhotoStatus(id: viewer.photo.id)
        }
        .font(.caption).foregroundStyle(Color.quiet)
        .lineLimit(1).minimumScaleFactor(0.6)
        // The black hears a thumb that comes down on it.
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("position")
    }

    private var pane: some View {
        let photo = viewer.photo, edits = PhotoEdits.shared.count[photo.id, default: 0]
        return ClipPane(photo: photo, edits: edits, clip: clip, say: { notice = $0 }) { player in
            ZoomPane(photo: photo, edits: edits, player: player, zoom: zoom, mayPinch: { viewer.stroke == nil || thumb.fingers.stirring > 1 }, pinched: { endStroke() }, mark: model.decisions[photo.id], actions: [
                ("Yes", { answer(.yes) }), ("No", { answer(.no) }), ("Next photo", { say(1) }), ("Previous photo", { say(-1) }), ("Undo", { undo() }), ("Back to Grid", { leave() }),
            ], flight: flight)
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
            .buttonStyle(VerdictButton(color: .no, fill: .noFill, isOn: clears(.no), height: isLow ? 44 : 54, isTall: isLow || isSideways, isNarrow: isSideways && !isLow))
            .accessibilityAddTraits(clears(.no) ? .isSelected : [])
            // VoiceOver presses without a finger.
            .accessibilityAction { answer(.no) }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { places[.no] = $0 }
    }

    private var yes: some View {
        Button("Yes", systemImage: "checkmark") { if presses.isAbout(viewer.photo.id, at: places[.yes] ?? .null) { answer(.yes) } }
            .buttonStyle(VerdictButton(color: .yes, fill: .yesFill, isOn: clears(.yes), height: isLow ? 44 : 54, isTall: isLow || isSideways, isNarrow: isSideways && !isLow))
            .accessibilityAddTraits(clears(.yes) ? .isSelected : [])
            .accessibilityAction { answer(.yes) }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { places[.yes] = $0 }
    }

    // MARK: Going on and marking

    /// Goes on or back through all the photos, in place. An end is felt and said, once in a touch. After a mark
    /// the hand has felt that, and two taps at once would be a blur.
    @discardableResult
    private func walk(_ by: Int, isFelt: Bool = true) -> Int {
        guard by != 0 else { return 0 }
        let moved = viewer.walk(by)
        if moved != 0 {
            heading = by > 0 ? 1 : -1
            // What was said belonged to the photo before.
            notice = nil
            if isFelt { Touch.next(opens: viewer.opens) }
        }
        if moved != by, viewer.stroke == nil || !saidEnd {
            saidEnd = true
            if isFelt { Touch.end() }
            let what = viewer.photo.isVideo ? "video" : "photo"
            notice = by > 0 ? "Last \(what)" : "First \(what)"
        }
        return moved
    }

    /// An arrow key. Held down, it goes on no faster than the pictures come: a photo waits for its picture, though
    /// not for long, because some can't be read.
    private func step(_ by: Int) {
        let now = ContinuousClock.now, isHeld = now - pace.key < .milliseconds(150), isRecent = now - pace.step < .milliseconds(400)
        pace.key = now
        if isHeld, isRecent, !ImageLoader.shared.hasPreview(viewer.photo.id) { return }
        pace.step = now
        walk(by)
    }

    /// VoiceOver went on or back, and hears which photo came.
    private func say(_ by: Int, after words: String = "") {
        guard walk(by, isFelt: words.isEmpty) != 0 || !words.isEmpty else { return }
        AccessibilityNotification.Announcement("\(words)\(viewer.place + 1) of \(viewer.count), \(decision.name)").post()
    }

    /// Whether this mark takes the photo's own away. Of a pair with one file marked so, it marks the other,
    /// so its button is not lit.
    private func clears(_ decision: Decision) -> Bool { model.decisions.isWhole(viewer.photo.id, decision) }

    /// Yes or No from a button, a key or VoiceOver. The next photo comes on the way he goes, in its stack first and
    /// then in the next one. At either end the photo stays and says so. One that takes a mark away stays.
    private func answer(_ decision: Decision) {
        let stays = clears(decision), words = mark(decision, stays: stays)
        if stays { AccessibilityNotification.Announcement(words).post() } else { say(viewer.way, after: "\(words). ") }
    }

    /// Yes or No for the photo in view. The same mark again takes it away. Answers what was done.
    private func mark(_ decision: Decision, stays: Bool = true) -> String {
        let id = viewer.photo.id, clears = clears(decision)
        // The button lights up or goes dark while the photo stays. For another photo it is right at once, and any
        // `withAnimation` here, also one of nil, would first light it for that one.
        if stays, !reduceMotion { withAnimation(.snappy(duration: 0.2)) { model.change { $0.toggle(id, decision) } } } else { model.change { $0.toggle(id, decision) } }
        if !clears { viewer.marked() }
        if clears { Touch.cleared() } else if decision == .yes { Touch.yes() } else { Touch.no() }
        return clears ? "Unmarked" : decision == .yes ? "Marked Yes" : "Marked No"
    }

    /// One finger, on the strip, on the photo or on the black around it. FlowTouch knows what it means.
    private func stroke(_ event: Stroke) {
        switch event {
        case .began(let point, let ground, let width, let above, let below):
            endStroke()
            // A stroke belongs to one finger. With another one down it is something else, such as a pinch.
            // Zoomed in, a finger moves the photo about, and only the strip goes through the photos.
            guard isShown, thumb.fingers.down <= 1, ground == .strip || !zoom.isIn else { return }
            (notice, saidEnd) = (nil, false)
            Touch.prepare()
            viewer.aim(FlowTouch(at: point, on: ground, above: above, below: below, caughtAt: caught ? ProcessInfo.processInfo.systemUptime : nil))
            running = Task {
                while !Task.isCancelled {
                    try? await Task.sleep(for: FlowTouch.tick)
                    guard !Task.isCancelled, var touch = viewer.stroke else { return }
                    let by = touch.runOn(width: width, at: ProcessInfo.processInfo.systemUptime)
                    if by != 0 {
                        let moved = walk(by)
                        // At the end of the list it rests, and goes on when the thumb turns round.
                        if moved != by { touch.blocked(by - moved) }
                    }
                    follow(touch)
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
            follow(touch)
            if touch.isClosing, let spot = thumb.spot { flight.pull(to: spot) }
        case .ended(let tap, let falling, let across):
            running?.cancel()
            let lifted = CGVector(dx: across, dy: falling)
            let wasResting = viewer.stroke?.isResting == true && !caught, speed = -Double(across / (viewer.stroke?.step ?? FlowTouch.pitch))
            let isFlick = viewer.stroke?.coasts(speed: across) == true && !reduceMotion
            if viewer.stroke?.closes(speed: falling) == true {
                viewer.aim(nil)
                leave(speed: lifted)
            } else if let verdict = viewer.lift() {
                AccessibilityNotification.Announcement(mark(verdict)).post()
            } else if isFlick {
                spin.endPush(atOnce: false)
                return spin.fling(speed, count: viewer.count)
            } else if let tap, wasResting {
                walk(tap)
            }
            stop()
            settle(speed: lifted)
        case .cancelled:
            endStroke()
        case .tapped(let side):
            // One of two thumbs that tap the strip in turn. No stroke is under way, so nothing is marked.
            endStroke()
            walk(side)
        }
    }

    /// Shows how far the stroke has come. The wheel turns with the finger, on the photo as on the strip. With Reduce
    /// Motion it stands still until the finger has it.
    private func follow(_ touch: FlowTouch) {
        viewer.aim(touch)
        spin.push(touch.push)
        if touch.isHeld || !reduceMotion { spin.hold(at: max(0, min(Double(viewer.count - 1), Double(viewer.place) + touch.along))) }
    }

    /// The wheel turns with a scroll. A photo gives way only a little past its border, so none flickers.
    private func turn(to place: Double) {
        spin.hold(at: place)
        if abs(place - Double(viewer.place)) > 0.6 { walk(Int(place.rounded()) - viewer.place) }
    }

    /// The wheel runs on, no finger holds it, and other photos are still to come.
    private var isRunningOn: Bool { spin.isPassing || scroll.isRunningOn }

    /// The wheel comes to rest at the photo in view.
    private func stop() {
        scroll.halt()
        spin.endPush(atOnce: reduceMotion)
        if spin.isHeld || spin.isCoasting { spin.go(to: viewer.place) }
    }

    /// Ends the stroke under way without a mark.
    private func endStroke() {
        running?.cancel()
        running = nil
        viewer.aim(nil)
        stop()
        settle()
    }

    /// The photo goes back to its place when a pull did not close the viewer.
    /// `speed` is how fast the finger was as it lifted, in points a second.
    private func settle(speed: CGVector = .zero) { if isShown { flight.settle(speed: speed) } }

    /// Reads the pictures around the photo in view, and keeps the large ones while he looks closely.
    private func aim() {
        preloader.aim(at: viewer.place, in: viewer.ids, heading: heading)
        ImageLoader.shared.keepSharp(isClose && !zoom.isAway ? viewer.closeUp(heading: heading) : [])
    }

    // MARK: Actions

    /// The viewer is gone at once, and the grid answers. The photo flies on into its tile by itself.
    private func leave(speed: CGVector = .zero) {
        guard isShown else { return }
        isShown = false
        flight.leave(speed: speed)
        close(viewer.stack)
    }

    /// The one that comes when this photo goes: the next one on his way, or at its end the one before.
    private func neighbour(of id: String) -> String? {
        guard let place = viewer.ids.firstIndex(of: id) else { return nil }
        return [place + viewer.way, place - viewer.way].first(where: viewer.ids.indices.contains).map { viewer.ids[$0] }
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

    /// Gone at once, and marked No. No app can delete without iOS asking, so it asks about all of them when he leaves.
    private func drop(_ id: String) {
        guard let photo = scan.source.photos.first(where: { $0.id == id }) else { return }
        Task {
            if let why = await Deletion().refusal(of: photo, dropping: true, in: scan) { notice = why; Touch.end(); return }
            // The viewer was closed meanwhile, or a second press was faster: iOS would not ask about it any more.
            guard isShown, viewer.ids.contains(id), let next = neighbour(of: id) ?? viewer.ids.first else { return }
            scan.drop(id, model)
            Touch.no()
            // With nothing left the viewer closes by itself.
            guard viewer.update(scan.stacks, showing: next) else { return }
            notice = "\(scan.dropped.count) to delete when you close"
            AccessibilityNotification.Announcement("\(notice!). \(viewer.place + 1) of \(viewer.count)").post()
        }
    }

    private func undo() {
        if let id = scan.takeBackDrop(model) {
            viewer.update(scan.stacks, showing: id)
            goOnFromHere()
            notice = "Not deleted"
            return
        }
        guard let undone = model.undo(in: scan.ids) else { return }
        notice = undone.text
        // The marks too, or a photo that the filter hid again would be missing from the list.
        scan.take(model.decisions)
        let scenes = scan.stacks
        // Go where the change is, unless it is in view already.
        let isInView = undone.ids.contains(viewer.photo.id)
        let target = isInView ? nil : undone.ids.first { id in scenes.contains { $0.photos.contains { $0.id == id } } }
        viewer.update(scenes, showing: target)
        goOnFromHere()
    }

    /// Undo came back to a photo. What the next press leads to is read first.
    private func goOnFromHere() {
        viewer.cameBack()
        heading = viewer.way
    }

    private var keys: some View {
        KeyCommands(isEnabled: true, keys: [
            // Held down, they would mark photos that he has not looked at.
            Key("Mark Yes", "f", repeats: false) { answer(.yes) },
            Key("Mark No", "d", repeats: false) { answer(.no) },
            Key("Previous Photo", UIKeyCommand.inputLeftArrow) { step(-1) },
            Key("Next Photo", UIKeyCommand.inputRightArrow) { step(1) },
            // The same letters as in Louppe on the Mac.
            Key("Previous Photo", "j") { step(-1) },
            Key("Next Photo", "l") { step(1) },
            Key("Previous Group", UIKeyCommand.inputUpArrow) { viewer.move(-1) },
            Key("Next Group", UIKeyCommand.inputDownArrow) { viewer.move(1) },
            Key("Zoom", "s", repeats: false) { zoom.toggle() },
            Key("Play or Pause", "k", repeats: false, isOn: viewer.photo.isVideo) { if viewer.photo.isVideo { clip.toggle() } },
            Key("Mute or Unmute", "m", repeats: false, isOn: viewer.photo.isVideo && !clip.isSoundless) { if viewer.photo.isVideo, !clip.isSoundless { clip.toggleSound() } },
            Key("Undo", "z", isOn: canUndo) { undo() },
            Key("Undo", "z", .command, isOn: canUndo) { undo() },
            Key("Share…", "s", .command, repeats: false) { share() },
            Key("Delete…", UIKeyCommand.inputDelete, repeats: false, isOn: scan.source.card == nil && !scan.isDeleting) { if scan.source.card == nil { delete(viewer.photo.id) } },
            Key("Back", UIKeyCommand.inputEscape, repeats: false) { leave() },
            Key("Back", " ", repeats: false) { leave() },
            Key("Back", "[", .command, repeats: false) { leave() },
        ].map { key in
            // While the wheel turns, a key only stops it: he has not looked at the photo that is there now. With the
            // fingers still on a trackpad, only Back goes on.
            Key(key.title, key.input, key.modifiers, repeats: key.repeats, isOn: key.isOn, isChosen: key.isChosen) {
                if isRunningOn { return stop() }
                if scroll.halt() {
                    stop()
                    guard key.title == "Back" else { return }
                }
                key.action()
            }
        })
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

/// A tap and a long press do different things here. Each is about the photo that was in view when the finger came down.
private struct DeleteButton: View {
    let id: String
    /// The finger that is down only stopped the wheel. VoiceOver presses without one.
    let isCatch: () -> Bool
    let tapped: (String) -> Void
    let held: (String) -> Void
    @State private var aimed: String?
    @State private var isPressed = false

    var body: some View {
        Label("Delete", systemImage: "trash").modifier(ViewerButtonLook())
            .onTapGesture { press(tapped) }
            .onLongPressGesture(minimumDuration: 0.5, maximumDistance: 30) { press(held) } onPressingChanged: { isPressed = $0; if $0 { aimed = id } }
            // What an earlier finger was about is nothing to the next one.
            .onChange(of: id) { if !isPressed { aimed = nil } }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Delete").accessibilityAddTraits(.isButton)
            .accessibilityAction { tapped(id) }
            .accessibilityAction(named: "Delete when I close") { held(id) }
    }

    private func press(_ act: (String) -> Void) {
        defer { aimed = nil }
        if !isCatch() { act(aimed ?? id) }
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
            .pointed(.circle, isOn: isEnabled)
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
            .pointed(shape)
    }
}

private struct SignAbove: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        VStack(spacing: 8) { configuration.icon; configuration.title }
    }
}
