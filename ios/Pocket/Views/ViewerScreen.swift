import SwiftUI

/// Where the viewer is: which scene, which shot, and what stands next to it.
@MainActor @Observable
final class Viewer {
    let scenes: [Stack]
    private(set) var scene: Int
    /// The shot in the first pane, and the one in the second when two are shown.
    private(set) var shots: [Int] = [0]
    /// The pane that decisions and the filmstrip act on.
    var active = 0

    init(scenes: [Stack], scene: Int, shot: Int) {
        self.scenes = scenes
        self.scene = scene
        shots = [shot]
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
    @Environment(\.horizontalSizeClass) private var widthClass
    @State private var viewer: Viewer
    @State private var zoom = SharedZoom()
    @State private var isShown = false
    @State private var pull: CGFloat = 0
    @State private var scrubStart: Int?
    @State private var cloudOnly: Set<String> = []
    private let close: (Stack) -> Void

    init(scenes: [Stack], scene: Int, close: @escaping (Stack) -> Void) {
        _viewer = State(initialValue: Viewer(scenes: scenes, scene: scene, shot: 0))
        self.close = close
    }

    private var decision: Decision? { model.decisions[viewer.photo.id] }
    private var ids: [String] { viewer.stack.photos.map(\.id) }

    var body: some View {
        VStack(spacing: 0) {
            top
            panes
                .offset(y: pull)
                .scaleEffect(1 - min(pull, 300) / 1500)
            if viewer.stack.count > 1 { Filmstrip(viewer: viewer, decisions: model.decisions) }
            controls
        }
        .background { Rectangle().fill(.background).opacity(1 - Double(min(pull, 300)) / 500).ignoresSafeArea() }
        .background { keys }
        .opacity(isShown ? 1 : 0)
        .scaleEffect(isShown || reduceMotion ? 1 : 0.97)
        .onAppear {
            let kept = viewer.stack.photos.firstIndex { model.decisions[$0.id] == .yes }
            if let kept { viewer.select(kept) }
            withAnimation(.easeOut(duration: 0.18)) { isShown = true }
        }
        .task(id: viewer.scene) {
            zoom.reset()
            for photo in viewer.stack.photos.prefix(40) { ImageLoader.shared.load(photo.id, .preview) { _ in } }
        }
        .sensoryFeedback(.selection, trigger: viewer.shots)
        .accessibilityAction(.escape) { leave() }
    }

    // MARK: Parts

    private var top: some View {
        HStack {
            Button("Back to grid", systemImage: "chevron.down", action: leave)
                .buttonStyle(ViewerButton())
            Spacer()
            VStack(spacing: 1) {
                if viewer.stack.count > 1 { Text("\(viewer.shot + 1) of \(viewer.stack.count)").font(.headline).monospacedDigit() }
                Text(viewer.photo.date.formatted(.dateTime.day().month(.wide).hour().minute()))
                    .font(viewer.stack.count > 1 ? .caption : .headline)
                    .foregroundStyle(viewer.stack.count > 1 ? .secondary : .primary)
                if cloudOnly.contains(viewer.photo.id) {
                    Label("Original is in iCloud", systemImage: "icloud").font(.caption).foregroundStyle(.secondary)
                }
            }
            .lineLimit(1).minimumScaleFactor(0.7)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("position")
            Spacer()
            Button(viewer.isPair ? "One" : "Two at once", systemImage: viewer.isPair ? "rectangle" : "rectangle.split.2x1") {
                withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) { viewer.togglePair() }
            }
            .buttonStyle(ViewerButton())
            .disabled(viewer.stack.count < 2)
            .opacity(viewer.stack.count < 2 ? 0 : 1)
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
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
        return ZoomPane(photo: photo, zoom: zoom, drag: { drag($0, in: index) }, tap: { viewer.active = index },
                        inCloud: { isAway in if isAway { cloudOnly.insert(photo.id) } })
            .overlay(alignment: .bottomTrailing) {
                if viewer.isPair, let decision = model.decisions[photo.id] { Mark(decision: decision).padding(10) }
            }
            .overlay {
                if viewer.isPair, viewer.active == index { Rectangle().strokeBorder(Color.louppeAccent, lineWidth: 3).allowsHitTesting(false) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var controls: some View {
        HStack(spacing: 12) {
            Button("No", systemImage: "xmark") { model.change { $0.toggle(viewer.photo.id, .no) } }
                .buttonStyle(VerdictButton(color: .no, isOn: decision == .no))
                .accessibilityAddTraits(decision == .no ? .isSelected : [])
            Button("Yes", systemImage: "checkmark") { model.change { $0.toggle(viewer.photo.id, .yes) } }
                .buttonStyle(VerdictButton(color: .yes, isOn: decision == .yes))
                .accessibilityAddTraits(decision == .yes ? .isSelected : [])
            if viewer.stack.count > 1 {
                Button("Only This") { keepOnly() }
                    .buttonStyle(VerdictButton(color: .yes, isOn: false))
                    .accessibilityHint("Marks this shot Yes and the others No, and returns to the grid")
            }
        }
        .frame(maxWidth: 520)
        .padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 6)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }

    // MARK: Actions

    private func leave() {
        let last = viewer.stack
        withAnimation(.easeIn(duration: 0.14)) { isShown = false } completion: { close(last) }
    }

    private func keepOnly() {
        model.change { $0.keepOnly(viewer.photo.id, of: ids) }
        leave()
    }

    /// Sideways flips through the scene in place, as the hold in the grid does; down goes back.
    private func drag(_ pan: UIPanGestureRecognizer, in index: Int) {
        let moved = pan.translation(in: pan.view)
        switch pan.state {
        case .began:
            viewer.active = index
            scrubStart = abs(pan.velocity(in: pan.view).x) >= abs(pan.velocity(in: pan.view).y) ? viewer.shot : nil
        case .changed:
            if let scrubStart, viewer.stack.count > 1 {
                let step = min(48, max(12, (pan.view?.bounds.width ?? 400) * 0.8 / CGFloat(viewer.stack.count)))
                let wanted = max(0, min(viewer.stack.count - 1, scrubStart - Int((moved.x / step).rounded(.towardZero))))
                if wanted != viewer.shot, !viewer.isPair || wanted != viewer.shots[1 - viewer.active] { viewer.select(wanted) }
            } else if scrubStart == nil {
                pull = max(0, moved.y)
            }
        default:
            if scrubStart != nil {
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

    private var keys: some View {
        KeyCommands(isEnabled: true) {
            Button("Yes") { model.change { $0.toggle(viewer.photo.id, .yes) } }.keyboardShortcut("f", modifiers: [])
            Button("No") { model.change { $0.toggle(viewer.photo.id, .no) } }.keyboardShortcut("d", modifiers: [])
            Button("Only This") { keepOnly() }.keyboardShortcut(.return, modifiers: [])
            Button("Two at Once") { viewer.togglePair() }.keyboardShortcut("s", modifiers: [])
            Button("Previous Shot") { viewer.step(-1) }.keyboardShortcut(.leftArrow, modifiers: [])
            Button("Next Shot") { viewer.step(1) }.keyboardShortcut(.rightArrow, modifiers: [])
            Button("Previous Scene") { viewer.move(-1) }.keyboardShortcut(.upArrow, modifiers: [])
            Button("Next Scene") { viewer.move(1) }.keyboardShortcut(.downArrow, modifiers: [])
            Button("Undo") { model.change { $0.undo() } }.keyboardShortcut("z", modifiers: [])
            Button("Undo") { model.change { $0.undo() } }.keyboardShortcut("z")
            Button("Back to Grid") { leave() }.keyboardShortcut(.escape, modifiers: [])
            Button("Back to Grid") { leave() }.keyboardShortcut(.space, modifiers: [])
        }
    }
}

struct Mark: View {
    let decision: Decision

    var body: some View {
        Image(systemName: decision == .yes ? "checkmark.circle.fill" : "xmark.circle.fill")
            .symbolRenderingMode(.palette)
            .foregroundStyle(.white, decision == .yes ? Color.yes : .no)
            .font(.title2)
            .accessibilityLabel(decision == .yes ? "Marked Yes" : "Marked No")
    }
}

private struct Filmstrip: View {
    let viewer: Viewer
    let decisions: Decisions

    var body: some View {
        ScrollViewReader { reader in
            ScrollView(.horizontal) {
                HStack(spacing: 4) {
                    ForEach(Array(viewer.stack.photos.enumerated()), id: \.element.id) { index, photo in
                        Button { viewer.select(index) } label: { frame(index, photo) }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Shot \(index + 1)")
                            .accessibilityValue(decisions[photo.id].name)
                            .accessibilityAddTraits(viewer.shots.contains(index) ? .isSelected : [])
                            .id(index)
                    }
                }
                .padding(.horizontal, 16)
            }
            .scrollIndicators(.hidden)
            .defaultScrollAnchor(.center, for: .alignment)
            .frame(height: 66)
            .onChange(of: viewer.shot, initial: true) { _, shot in reader.scrollTo(shot, anchor: .center) }
            .onChange(of: viewer.scene) { reader.scrollTo(viewer.shot, anchor: .center) }
        }
        .padding(.top, 8)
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
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.labelStyle(.iconOnly)
            .font(.body.weight(.medium))
            .frame(width: 44, height: 44)
            .contentShape(.circle)
            .glassEffect(.regular.interactive(), in: .circle)
    }
}

private struct VerdictButton: ButtonStyle {
    let color: Color
    let isOn: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(isOn ? .white : color)
            .lineLimit(1).minimumScaleFactor(0.7)
            .frame(maxWidth: .infinity, minHeight: 54)
            .padding(.horizontal, 6)
            .background(isOn ? color : Color(uiColor: .secondarySystemBackground), in: .capsule)
            .contentShape(.capsule)
            .opacity(configuration.isPressed ? 0.6 : 1)
    }
}
