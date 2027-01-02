import AVFoundation
import SwiftUI

/// Play, a line to move along and the sound, over the lower edge of a video as in Photos.
struct ClipBar: View {
    let clip: Clip
    static let height: CGFloat = 48

    var body: some View {
        HStack(spacing: 4) {
            if clip.part != nil {
                Button("Stop", systemImage: "stop.fill") { clip.stopOpening() }.modifier(Look())
            } else {
                Button(clip.isPlaying ? "Pause" : "Play", systemImage: clip.isPlaying ? "pause.fill" : "play.fill") { clip.toggle() }
                    .modifier(Look()).contentTransition(.symbolEffect(.replace)).moves(with: clip.isPlaying)
            }
            Group {
                if let part = clip.part { ProgressView(value: part).accessibilityLabel("Loading the video") } else { line }
            }
            Button(clip.isMuted ? "Unmute" : "Mute", systemImage: clip.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill") { clip.toggleSound() }
                .modifier(Look()).contentTransition(.symbolEffect(.replace)).moves(with: clip.isMuted)
                .disabled(clip.isSoundless)
        }
        .frame(height: Self.height)
        .contentShape(.capsule)
        // What falls beside the buttons and the line is not meant for the photo under them.
        .onTapGesture {}
        .glassEffect(.regular.interactive(), in: .capsule)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("clip bar")
        .tint(.white).foregroundStyle(.white)
        .frame(maxWidth: 560)
        .padding(.horizontal, 16).padding(.bottom, 10)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }

    private var line: some View {
        ClipLine(time: clip.time, length: clip.length, isReady: clip.isReady, hold: { clip.hold($0) }, move: { clip.go(to: $0) })
    }

    private struct Look: ViewModifier {
        func body(content: Content) -> some View {
            content.labelStyle(.iconOnly).buttonStyle(.plain).font(.title3)
                .frame(width: 52, height: ClipBar.height).contentShape(.rect).pointed(.circle)
        }
    }
}

/// The system's line for media, without a thumb.
private struct ClipLine: UIViewRepresentable {
    let time: Double
    let length: Double
    let isReady: Bool
    let hold: (Bool) -> Void
    let move: (Double) -> Void

    final class Line: UISlider {
        var hold: (Bool) -> Void = { _ in }
        var move: (Double) -> Void = { _ in }

        override func accessibilityIncrement() { step(1) }
        override func accessibilityDecrement() { step(-1) }

        private func step(_ by: Float) {
            value += by * max(1, maximumValue / 10)
            move(Double(value))
        }
    }

    func makeUIView(context: Context) -> Line {
        let line = Line()
        line.sliderStyle = .thumbless
        line.minimumTrackTintColor = .white
        line.accessibilityLabel = "Place in the Video"
        line.addAction(UIAction { [unowned line] _ in line.hold(true) }, for: .touchDown)
        line.addAction(UIAction { [unowned line] _ in line.move(Double(line.value)) }, for: .valueChanged)
        line.addAction(UIAction { [unowned line] _ in line.hold(false) }, for: [.touchUpInside, .touchUpOutside, .touchCancel])
        line.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return line
    }

    func updateUIView(_ line: Line, context: Context) {
        (line.hold, line.move) = (hold, move)
        line.isEnabled = isReady
        line.maximumValue = Float(max(length, 0.1))
        if !line.isTracking { line.value = Float(time) }
        line.accessibilityValue = "\(CardWords.length(time)) of \(CardWords.length(length))"
    }
}

/// A pane that plays the video in it, in its place and at its zoom.
struct ClipPane<Pane: View>: View {
    let photo: Photo
    let edits: Int
    let clip: Clip
    let say: (String) -> Void
    @ViewBuilder let pane: (AVPlayer?) -> Pane

    var body: some View {
        pane(clip.player(of: photo.id))
            .overlay(alignment: .bottom) {
                ZStack { if photo.isVideo { ClipBar(clip: clip) } }.animation(.easeOut(duration: 0.15), value: photo.isVideo)
            }
            .onChange(of: "\(photo.id) \(edits)", initial: true) { clip.show(photo, edits: edits) }
            .onChange(of: clip.problem) { if let problem = clip.problem { say(problem); clip.problem = nil } }
            .task(id: "\(photo.id) \(edits)") {
                guard photo.isVideo else { return }
                // Not for one that is only flicked past.
                try? await Task.sleep(for: .milliseconds(200))
                if !Task.isCancelled { await clip.prepare() }
            }
    }
}
