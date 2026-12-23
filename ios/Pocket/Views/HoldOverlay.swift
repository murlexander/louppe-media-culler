import SwiftUI

/// The hold in progress. It is shown above the navigation bar, which must not move meanwhile.
@MainActor @Observable final class HoldState { var current: GridController.Holding? }

/// What the thumb sees while it holds a tile: the shot, where it sits in its stack, and what
/// lifting would do.
struct HoldOverlay: View {
    let holding: GridController.Holding
    let decisions: Decisions

    private var gesture: HoldGesture { holding.gesture }
    private var photo: Photo { holding.stack.photos[gesture.index] }

    var body: some View {
        VStack(spacing: 14) {
            sign(.yes, "checkmark", armed: gesture.verdict == .yes)
            HeldPhoto(photo: photo)
                .overlay {
                    if let verdict = gesture.verdict {
                        RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(verdict == .yes ? Color.yes : .no, lineWidth: 6)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if holding.stack.count > 1 { ticks }
            sign(.no, "xmark", armed: gesture.verdict == .no)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { Rectangle().fill(.background.opacity(0.94)).ignoresSafeArea() }
        .task(id: holding.stack.id) {
            for photo in holding.stack.photos.prefix(40) { ImageLoader.shared.load(photo.id, .preview) { _ in } }
        }
        .accessibilityIdentifier("hold")
    }

    private func sign(_ decision: Decision, _ symbol: String, armed: Bool) -> some View {
        Image(systemName: symbol)
            .font(.title2.weight(.semibold))
            .foregroundStyle(armed ? .white : decision == .yes ? Color.yes : .no)
            .frame(width: 52, height: 52)
            .background(armed ? (decision == .yes ? Color.yes : .no) : .clear, in: .circle)
            .overlay { Circle().strokeBorder(decision == .yes ? Color.yes : .no, lineWidth: armed ? 0 : 1.5).opacity(0.6) }
    }

    private var ticks: some View {
        HStack(spacing: 3) {
            ForEach(Array(holding.stack.photos.enumerated()), id: \.element.id) { index, photo in
                Capsule()
                    .fill(index == gesture.index ? Color.primary : decisions[photo.id] == .yes ? .yes : decisions[photo.id] == .no ? .no : Color.secondary.opacity(0.4))
                    .frame(maxWidth: 22)
                    .frame(height: index == gesture.index ? 8 : 4)
            }
        }
        .frame(height: 10)
        .padding(.horizontal, 16)
    }
}

private struct HeldPhoto: View {
    let photo: Photo
    @State private var image: UIImage?

    var body: some View {
        Color.clear
            .aspectRatio(photo.aspectRatio, contentMode: .fit)
            .overlay {
                // The copy at hand shows at once, so sliding never waits.
                if let image = image ?? ImageLoader.shared.ready(photo.id) { Image(uiImage: image).resizable() }
            }
            .clipShape(.rect(cornerRadius: 10, style: .continuous))
            .task(id: photo.id) {
                image = nil
                ImageLoader.shared.load(photo.id, .preview) { image = $0 }
            }
    }
}
