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
    /// The stroke of a flow that is under way, on the strip or on the photo.
    var stroke: FlowTouch?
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

    /// The first place after the photo in view whose photo passes.
    func place(after here: Int, where passes: (String) -> Bool) -> Int? {
        ids.indices.dropFirst(here + 1).first { passes(ids[$0]) }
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
    func step(_ by: Int, staysInScene: Bool = false) {
        var next = shot + by
        if isPair, next == shots[1 - active] { next += by }
        if stack.photos.indices.contains(next) { shots[active] = next } else if !staysInScene, !isPair { move(by) }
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
    @State private var viewer: Viewer
    @State private var zoom = SharedZoom()
    @State private var isShown = false
    @State private var pull: CGFloat = 0
    @State private var scrubStart: Int?
    @State private var notice: String?
    @State private var flow = Flow.remembered
    @State private var hint: String?
    @State private var preloader = Preloader()
    /// 1 while he goes forwards, -1 backwards: more is read ahead on that side.
    @State private var heading = 1
    /// A sideways drag on a photo that only zooms. It does nothing.
    @State private var isIdleDrag = false
    /// A drag through all the photos with Buttons: the place and the spot it began at, and the steps so far.
    @State private var lineFrom: (place: Int, x: CGFloat)?
    @State private var lineSteps = 0
    /// Lets the photos run on while the thumb rests at an end of the strip.
    @State private var running: Task<Void, Never>?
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

    var body: some View {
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
        #if DEBUG
        .background { if FlickClock.isOn { TouchWatching() } }
        #endif
        .preferredColorScheme(.dark)
        .environment(\.colorScheme, .dark)
        .tint(.louppeAccent)
        .opacity(isShown ? 1 : 0)
        .scaleEffect(isShown || reduceMotion ? 1 : 0.97)
        .onAppear { withAnimation(.easeOut(duration: 0.18)) { isShown = true } }
        .onChange(of: scan.days) {
            if !viewer.update(scan.days.flatMap(\.stacks)) { close(viewer.stack, nil) }
        }
        .task(id: viewer.stack) {
            for photo in viewer.stack.photos.prefix(60) { CloudState.shared.check(photo.id) }
        }
        // The zoom stays from photo to photo, so that two of them can be judged on the same detail.
        .onChange(of: viewer.photo.id, initial: true) { preloader.aim(at: viewer.place, in: viewer.ids, heading: heading) }
        .onChange(of: viewer.ids) { preloader.aim(at: viewer.place, in: viewer.ids, heading: heading) }
        .onDisappear { preloader.stop() }
        .onAppear { hint = flow.firstHint }
        .onChange(of: flow) {
            Flow.remembered = flow
            // Two at once belong to the buttons. The photo he acts on stays.
            if viewer.isPair { viewer.togglePair() }
            viewer.stroke = nil
            pull = 0
            hint = flow.firstHint
        }
        .task(id: viewer.shots.map { viewer.stack.photos[$0].id }) {
            // Long enough to have looked at it, not just flipped past.
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            for shot in viewer.shots { model.saw(viewer.stack.photos[shot].id) }
        }
        .sensoryFeedback(.selection, trigger: flow == .buttons ? viewer.photo.id : "")
        .accessibilityAction(.escape) { leave() }
    }

    private var upright: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                backButton; undoButton
                Spacer(minLength: 4)
                position
                Spacer(minLength: 4)
                flowSwitch; pairButton; stackMenu
            }
            .padding(.horizontal, 16).padding(.vertical, 8)
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            photoArea
            if viewer.stack.count > 1 { Filmstrip(viewer: viewer, decisions: model.decisions, axis: .horizontal) }
            controls
                .frame(maxWidth: 520)
                .padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 6)
                .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        }
    }

    private var low: some View {
        HStack(spacing: 0) {
            photoArea.ignoresSafeArea(edges: .vertical)
            if viewer.stack.count > 1 { Filmstrip(viewer: viewer, decisions: model.decisions, axis: .vertical).ignoresSafeArea(edges: .vertical) }
            VStack(spacing: 8) {
                HStack { backButton; Spacer(); undoButton }
                position
                flowSwitch
                Spacer(minLength: 0)
                controls
                Spacer(minLength: 0)
                HStack { pairButton; Spacer(); stackMenu }
            }
            .frame(width: 128)
            .padding(.leading, 10).padding(.vertical, 12)
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        }
    }

    /// A flow with the strip: the photo, the strip under the thumb, and one quiet row below it.
    private var uprightFlow: some View {
        VStack(spacing: 0) {
            photoArea
            rail.frame(height: 60).frame(maxWidth: 560)
            HStack(spacing: 8) {
                backButton; undoButton
                Spacer(minLength: 4)
                position
                Spacer(minLength: 4)
                if viewer.stack.count > 1 { stackMenu }
                flowSwitch
            }
            .padding(.horizontal, 16).padding(.top, 2).padding(.bottom, 6)
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        }
    }

    private var lowFlow: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                photoArea
                rail.frame(height: 48)
            }
            .ignoresSafeArea(edges: .top)
            VStack(spacing: 8) {
                HStack { backButton; Spacer(); undoButton }
                position
                Spacer(minLength: 0)
                HStack { if viewer.stack.count > 1 { stackMenu }; Spacer(); flowSwitch }
            }
            .frame(width: 128)
            .padding(.leading, 10).padding(.vertical, 12)
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        }
    }

    private var rail: some View {
        Rail(viewer: viewer, decisions: model.decisions, stroke: { stroke($0, direction: 1, steps: true) }, step: { walk($0) })
    }

    private var photoArea: some View {
        panes
            .offset(y: pull)
            .scaleEffect(1 - min(pull, 300) / 1500)
            .overlay(alignment: .bottomTrailing) {
                // What is marked is always in sight, beside the thumb.
                if flow.hasRail, let decision { Mark(decision: decision, font: .system(size: 40)).padding(12).allowsHitTesting(false).accessibilityHidden(true) }
            }
            .overlay {
                if let stroke = viewer.stroke, let leaning = stroke.leaning {
                    // High up for either verdict, where a thumb that works low never covers it.
                    VerdictSign(verdict: leaning, isArmed: stroke.verdict != nil, clears: decision == leaning)
                        .frame(maxHeight: .infinity, alignment: .top)
                        .padding(.top, 48)
                        .allowsHitTesting(false)
                }
            }
            .overlay {
                if let verdict = viewer.stroke?.verdict {
                    Rectangle().strokeBorder(decision == verdict ? Color(white: 0.6) : verdict == .yes ? Color.yes : .no, lineWidth: 5).allowsHitTesting(false)
                }
            }
            .overlay(alignment: .bottom) {
                VStack(spacing: 6) {
                    if let hint { FlowHint(text: hint) { self.hint = nil } }
                    Notices(text: $notice)
                }
                .padding(.bottom, 8)
            }
    }

    // MARK: Parts

    private var backButton: some View {
        Button("Back to grid", systemImage: "chevron.down", action: leave).buttonStyle(ViewerButton())
    }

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
            // The largest text leaves room for the time only. The day stands above the grid.
            Text(viewer.photo.when(textSize.isAccessibilitySize ? .dateTime.hour().minute() : .dateTime.day().month().hour().minute()))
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
            if viewer.stack.count > 1 {
                Section {
                    Button("Take This Shot Out", systemImage: "rectangle.portrait.and.arrow.right") { takeOut() }
                    if viewer.shot > 0 { Button("Split Before This Shot", systemImage: "square.split.1x2") { split() } }
                }
            }
            Section {
                if viewer.scene > 0 { Button("Join with Previous Scene", systemImage: "arrow.up") { join(-1) } }
                if viewer.scene + 1 < viewer.scenes.count { Button("Join with Next Scene", systemImage: "arrow.down") { join(1) } }
            }
            if viewer.stack.count > 1 {
                Section { Button("Mark All \(viewer.stack.count) Shots No", systemImage: "xmark") { model.change { $0.mark(ids, .no) } } }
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
        return ZoomPane(photo: photo, zoom: zoom, drag: { drag($0, in: index) }, tap: { side in
            if flow == .tap { if side != 0 { walk(side) } } else { viewer.active = index }
        }, hasSides: flow == .tap, mark: model.decisions[photo.id], actions: [
            ("Yes", { mark(.yes) }), ("No", { mark(.no) }), ("Next photo", { walk(1) }), ("Previous photo", { walk(-1) }), ("Undo", { undo() }),
        ])
            .overlay(alignment: .bottomTrailing) {
                if viewer.isPair, let decision = model.decisions[photo.id] { Mark(decision: decision).padding(10) }
            }
            .overlay { if photo.isVideo { VideoButton(photo: photo).id(photo.id) } }
            .overlay {
                if viewer.isPair, viewer.active == index { Rectangle().strokeBorder(Color.louppeAccent, lineWidth: 3).allowsHitTesting(false) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private var controls: some View {
        let isStack = viewer.stack.count > 1
        if isLow {
            VStack(spacing: 8) { yes; no; if isStack { onlyThis } }
        } else if textSize.isAccessibilitySize {
            VStack(spacing: 8) { HStack(spacing: 8) { no; yes }; if isStack { onlyThis } }
        } else {
            HStack(spacing: 12) { no; yes; if isStack { onlyThis } }
        }
    }

    private var no: some View {
        Button("No", systemImage: "xmark") { mark(.no) }
            .buttonStyle(VerdictButton(color: .no, fill: .noFill, isOn: decision == .no, height: isLow ? 46 : 54))
            .accessibilityAddTraits(decision == .no ? .isSelected : [])
    }

    private var yes: some View {
        Button("Yes", systemImage: "checkmark") { mark(.yes) }
            .buttonStyle(VerdictButton(color: .yes, fill: .yesFill, isOn: decision == .yes, height: isLow ? 46 : 54))
            .accessibilityAddTraits(decision == .yes ? .isSelected : [])
    }

    private var onlyThis: some View {
        Button("Only This") { keepOnly() }
            .buttonStyle(VerdictButton(color: .yes, fill: .yesFill, isOn: false, height: isLow ? 46 : 54))
            .accessibilityHint("Marks this shot Yes and the others you have looked at No, and returns to the grid")
    }

    // MARK: Flows

    /// Goes on or back through all the photos, in place. An end is felt and said.
    @discardableResult
    private func walk(_ by: Int) -> Int {
        guard by != 0 else { return 0 }
        hint = nil
        let moved = viewer.walk(by)
        if moved != 0 {
            heading = by > 0 ? 1 : -1
            if flow.hasRail { Touch.next() }
        }
        if moved != by {
            Touch.end()
            notice = by > 0 ? "Last photo" : "First photo"
        }
        return moved
    }

    /// Yes or No for the photo in view. The same mark again takes it away, as F and D do.
    private func mark(_ decision: Decision) {
        let id = viewer.photo.id, clears = model.decisions[id] == decision
        hint = nil
        model.change { $0.toggle(id, decision) }
        guard flow.hasRail else { return }
        if clears { Touch.cleared() } else if decision == .yes { Touch.yes() } else { Touch.no() }
        AccessibilityNotification.Announcement(clears ? "Unmarked" : decision == .yes ? "Marked Yes" : "Marked No").post()
        guard flow.movesOn, !clears else { return }
        // The photo leaves, so its mark is said in words. The strip keeps it in colour.
        notice = decision == .yes ? "Marked Yes" : "Marked No"
        if let next = viewer.place(after: viewer.place, where: { model.decisions[$0] == nil }) {
            heading = 1
            viewer.go(to: next)
        } else {
            notice = "No unmarked photo after this one"
        }
    }

    /// One finger on the strip or on the photo: sideways flicks, up or down decides, lifting marks.
    private func stroke(_ event: Stroke, direction: Int, steps: Bool) {
        switch event {
        case .began(let point, let width):
            viewer.stroke = FlowTouch(start: point, direction: direction, steps: steps)
            running?.cancel()
            guard width > 0 else { return }
            running = Task {
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(150))
                    guard !Task.isCancelled, var touch = viewer.stroke else { return }
                    let by = touch.runOn(width: width)
                    // At the end of the list it stops, and says so once.
                    if by != 0 { if walk(by) == by { viewer.stroke = touch } else { return } }
                }
            }
        case .moved(let point):
            guard var touch = viewer.stroke else { return }
            let armed = touch.verdict
            let by = touch.move(to: point)
            if by != 0 {
                let moved = walk(by)
                if moved != by { touch.blocked(by - moved) }
            }
            if touch.verdict != nil, touch.verdict != armed { Touch.armed() }
            viewer.stroke = touch
        case .ended(let tap):
            running?.cancel()
            let touch = viewer.stroke
            viewer.stroke = nil
            if let verdict = touch?.verdict { mark(verdict) } else if let tap, touch?.isResting == true { walk(tap) }
        case .cancelled:
            running?.cancel()
            viewer.stroke = nil
        }
    }

    /// A stroke on the photo itself, where the flow has one.
    private func push(_ pan: UIPanGestureRecognizer) {
        let point = pan.location(in: pan.view), moved = pan.translation(in: pan.view), steps = flow == .swipe
        switch pan.state {
        case .began:
            stroke(.began((pan.view as? PaneView)?.touchDown ?? CGPoint(x: point.x - moved.x, y: point.y - moved.y), width: 0), direction: -1, steps: steps)
            stroke(.moved(point), direction: -1, steps: steps)
        case .changed: stroke(.moved(point), direction: -1, steps: steps)
        case .ended: stroke(.ended(tap: nil), direction: -1, steps: steps)
        default: stroke(.cancelled, direction: -1, steps: steps)
        }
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

    private func takeOut() {
        let photos = viewer.stack.photos, shot = viewer.shot
        var rest = photos
        let taken = rest.remove(at: shot)
        regroup([rest, [taken]], as: .split, showing: rest[min(shot, rest.count - 1)].id, saying: "Shot \(shot + 1) now stands alone")
    }

    private func split() {
        let photos = viewer.stack.photos, shot = viewer.shot
        regroup([Array(photos[..<shot]), Array(photos[shot...])], as: .split, showing: photos[shot].id, saying: "Split into \(shot) and \(photos.count - shot)")
    }

    private func join(_ by: Int) {
        let photos = (viewer.stack.photos + viewer.scenes[viewer.scene + by].photos).sorted { $0.date < $1.date }
        regroup([photos], as: .join, showing: viewer.photo.id, saying: "\(photos.count) shots in one stack")
    }

    /// Sideways flips through the scene in place, as the hold in the grid does; down goes back.
    /// Without grouping every photo stands alone, and sideways goes through all of them, 30 points each.
    private func drag(_ pan: UIPanGestureRecognizer, in index: Int) {
        if flow.pushesPhoto { return push(pan) }
        let moved = pan.translation(in: pan.view), point = pan.location(in: pan.view)
        switch pan.state {
        case .began:
            viewer.active = index
            let isSideways = abs(pan.velocity(in: pan.view).x) >= abs(pan.velocity(in: pan.view).y)
            let walksLine = isSideways && flow == .buttons && !scan.isGrouped
            lineFrom = walksLine ? (viewer.place, (pan.view as? PaneView)?.touchDown.x ?? point.x - moved.x) : nil
            lineSteps = 0
            scrubStart = isSideways && flow == .buttons && !walksLine ? viewer.shot : nil
            isIdleDrag = isSideways && flow != .buttons
            if walksLine { follow(point.x) }
        case .changed:
            if isIdleDrag { return }
            if lineFrom != nil {
                follow(point.x)
            } else if let scrubStart, viewer.stack.count > 1 {
                let step = min(48, max(12, (pan.view?.bounds.width ?? 400) * 0.8 / CGFloat(viewer.stack.count)))
                let wanted = max(0, min(viewer.stack.count - 1, scrubStart - Int((moved.x / step).rounded(.towardZero))))
                if wanted != viewer.shot, !viewer.isPair || wanted != viewer.shots[1 - viewer.active] { viewer.select(wanted) }
            } else if scrubStart == nil {
                pull = max(0, moved.y)
            }
        default:
            if lineFrom != nil {
                lineFrom = nil
            } else if isIdleDrag {
                isIdleDrag = false
            } else if scrubStart != nil {
                // A lone photo, or the end of a stack: the swipe goes on to the next scene.
                let start = scrubStart ?? 0
                let isAtEnd = moved.x < 0 ? start == viewer.stack.count - 1 : start == 0
                if pan.state == .ended, abs(moved.x) > 60, isAtEnd, !viewer.isPair { viewer.move(moved.x < 0 ? 1 : -1) }
            } else if pan.state == .ended, pull > 110 || pan.velocity(in: pan.view).y > 900 {
                leave()
            } else {
                withAnimation(.snappy) { pull = 0 }
            }
            scrubStart = nil
        }
    }

    /// The finger is here now. A step needs a full 30 points, so a finger that rests on a border
    /// does not flip between two photos.
    private func follow(_ x: CGFloat) {
        guard let from = lineFrom else { return }
        let far = (from.x - x) / 30
        var steps = lineSteps
        if far >= CGFloat(steps) + 1 { steps = Int(far.rounded(.down)) } else if far <= CGFloat(steps) - 1 { steps = Int(far.rounded(.up)) }
        guard steps != lineSteps else { return }
        lineSteps = steps
        let by = from.place + steps - viewer.place
        // At an end the drag starts over from here, so that turning round acts at once.
        if by != 0, walk(by) != by { (lineFrom, lineSteps) = ((viewer.place, x), 0) }
    }

    private var keys: some View {
        KeyCommands(isEnabled: true, keys: [
            Key("Yes", "f") { mark(.yes) },
            Key("No", "d") { mark(.no) },
            Key("Only This", "\r") { keepOnly() },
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
    }
}

private struct VerdictButton: ButtonStyle {
    /// As text on the plain button, and under white text when it is on.
    let color: Color
    let fill: Color
    let isOn: Bool
    var height: CGFloat = 54

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(isOn ? .white : color)
            .lineLimit(1).minimumScaleFactor(0.5)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: height)
            .background(isOn ? fill : Color(white: 0.18), in: .capsule)
            .contentShape(.capsule)
            .opacity(configuration.isPressed ? 0.6 : 1)
    }
}
