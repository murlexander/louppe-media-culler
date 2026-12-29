import SwiftUI

/// The strip under the photo: a tick for every photo, and the one in view in the middle. A Yes
/// stands higher and a No hangs lower, each in its colour. The thumb slides along the
/// strip to flick, and the ticks follow it. A push up or down from where it landed marks.
struct Rail: View {
    let viewer: Viewer
    let decisions: Decisions
    /// For VoiceOver, which reads the strip as one element.
    let step: (Int) -> Void

    private static let spacing: CGFloat = 12
    /// Room for the tick of the photo in view with the line around it.
    static let height: CGFloat = 48
    /// The ticks spread no wider than this, on an iPad too. The touch takes the whole width.
    static let widest: CGFloat = 560

    var body: some View {
        Canvas { context, size in
            let place = viewer.place, count = viewer.count, middle = size.width / 2, y = size.height / 2
            let reach = Int(min(middle, Self.widest / 2) / Self.spacing)
            for offset in -reach...reach {
                let index = place + offset, x = middle + CGFloat(offset) * Self.spacing
                guard index >= -1, index <= count else { continue }
                // Where the list ends there is a bar, and nothing beyond it.
                if index == -1 || index == count {
                    context.fill(Path(CGRect(x: x - 1, y: y - 15, width: 2, height: 30)), with: .color(.white.opacity(0.5)))
                    continue
                }
                let decision = decisions[viewer.id(at: index)], isHere = offset == 0
                let tick = Self.tick(decision, isHere: isHere, x: x, y: y)
                let color: Color = decision == .yes ? .yes : decision == .no ? .no : .white.opacity(isHere ? 1 : 0.4)
                context.fill(Path(roundedRect: tick, cornerRadius: tick.width / 2), with: .color(color))
                if isHere, decision != nil {
                    context.stroke(Path(roundedRect: CGRect(x: x - 7, y: y - 23, width: 14, height: 46), cornerRadius: 7), with: .color(.white), lineWidth: 1.5)
                }
            }
        }
        .allowsHitTesting(false)
        .frame(height: Self.height)
        .background { ThumbArea(place: .strip) }
        .accessibilityElement()
        .accessibilityLabel("Photos")
        .accessibilityValue("\(viewer.place + 1) of \(viewer.count), \(decisions[viewer.photo.id].name)")
        .accessibilityHint("Swipe up or down with one finger to go through the photos")
        .accessibilityAdjustableAction { step($0 == .increment ? 1 : -1) }
        .accessibilityIdentifier("rail")
    }

    /// Where the tick of a photo is drawn around the middle at `y`: a Yes above it, a No below it,
    /// and a photo without a mark across it.
    nonisolated static func tick(_ decision: Decision?, isHere: Bool, x: CGFloat, y: CGFloat) -> CGRect {
        let width: CGFloat = isHere ? 6 : 4, marked: CGFloat = isHere ? 21 : 14, open: CGFloat = isHere ? 30 : 10
        switch decision {
        case .yes: return CGRect(x: x - width / 2, y: y - marked, width: width, height: marked)
        case .no: return CGRect(x: x - width / 2, y: y, width: width, height: marked)
        case nil: return CGRect(x: x - width / 2, y: y - open / 2, width: width, height: open)
        }
    }
}
