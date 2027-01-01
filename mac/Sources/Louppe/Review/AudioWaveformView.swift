import SwiftUI

struct AudioWaveformView: View {
    let analysis: AudioLevelAnalysis
    let progress: Double

    var body: some View {
        Canvas { context, size in
            let channels = analysis.channels
            guard !channels.isEmpty else { return }
            let channelHeight = size.height / CGFloat(channels.count)

            for (channelIndex, channel) in channels.enumerated() {
                let centerY = (CGFloat(channelIndex) + 0.5) * channelHeight
                let amplitude = max(1, channelHeight / 2 - 7)
                var baseline = Path()
                baseline.move(to: CGPoint(x: 0, y: centerY))
                baseline.addLine(to: CGPoint(x: size.width, y: centerY))
                context.stroke(
                    baseline,
                    with: .color(Color.secondary.opacity(0.28)),
                    lineWidth: 1
                )

                let bins = channel.envelope
                guard !bins.isEmpty else { continue }
                let columns = min(
                    bins.count,
                    max(1, Int(size.width.rounded(.down)))
                )
                let columnWidth = size.width / CGFloat(columns)
                var waveform = Path()
                for column in 0..<columns {
                    let start = column * bins.count / columns
                    let end = max(start + 1, (column + 1) * bins.count / columns)
                    var minimum = Float.zero
                    var maximum = Float.zero
                    for bin in bins[start..<min(end, bins.count)] {
                        minimum = min(minimum, bin.minimum)
                        maximum = max(maximum, bin.maximum)
                    }
                    let x = (CGFloat(column) + 0.5) * columnWidth
                    waveform.move(to: CGPoint(
                        x: x,
                        y: centerY - CGFloat(maximum) * amplitude
                    ))
                    waveform.addLine(to: CGPoint(
                        x: x,
                        y: centerY - CGFloat(minimum) * amplitude
                    ))
                }
                context.stroke(
                    waveform,
                    with: .color(Color.secondary),
                    lineWidth: max(1, columnWidth * 0.76)
                )
            }

            var playhead = Path()
            let boundedProgress = min(max(progress, 0), 1)
            let x = CGFloat(boundedProgress) * size.width
            playhead.move(to: CGPoint(x: x, y: 0))
            playhead.addLine(to: CGPoint(x: x, y: size.height))
            context.stroke(
                playhead,
                with: .color(Color.primary.opacity(0.8)),
                lineWidth: 1
            )
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.text("Audio waveform"))
        .accessibilityValue(L10n.text("Playback position \(Int(min(max(progress, 0), 1) * 100)) percent"))
    }
}
