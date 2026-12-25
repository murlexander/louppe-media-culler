import SwiftUI

/// The hold in progress. It is shown above the navigation bar, which must not move meanwhile.
@MainActor @Observable final class HoldState {
    var current: GridController.Holding? {
        didSet { if isHolding != (current != nil) { isHolding = current != nil } }
    }
    /// Changes twice in a hold, where `current` changes with every move of the finger.
    private(set) var isHolding = false
}

/// What the thumb sees while it holds a tile: the shot, its place in the stack or among all photos
/// shown, and what lifting would do. Always dark, so that a photo is judged against the same surround in either appearance.
struct HoldOverlay: View {
    @Environment(PocketModel.self) private var model
    let holding: GridController.Holding
    @State private var pictures = HoldPictures()

    private var gesture: HoldGesture { holding.gesture }
    private var photo: Photo { holding.photos[gesture.index] }

    var body: some View {
        GeometryReader { space in
            let place = HoldLayout(size: space.size, ratio: photo.aspectRatio, finger: CGPoint(x: holding.finger.x - space.frame(in: .global).minX, y: holding.finger.y - space.frame(in: .global).minY))
            HeldPhoto(photo: photo)
                .overlay {
                    if let verdict = gesture.verdict {
                        RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(verdict == .yes ? Color.yes : .no, lineWidth: 6)
                    }
                }
                .frame(width: place.photo.width, height: place.photo.height)
                .position(x: place.photo.midX, y: place.photo.midY)
            caption
                .frame(width: place.caption.width, height: place.caption.height)
                .position(x: place.caption.midX, y: place.caption.midY)
            sign(.yes, "checkmark", armed: gesture.verdict == .yes).position(place.yes)
            sign(.no, "xmark", armed: gesture.verdict == .no).position(place.no)
        }
        .background { Color.surround.ignoresSafeArea() }
        .environment(\.colorScheme, .dark)
        .task {
            guard !gesture.isRow else { return }
            for photo in holding.photos.prefix(40) { ImageLoader.shared.load(photo.id, .preview, isNear: true) { _ in } }
            for photo in holding.photos.prefix(60) { CloudState.shared.check(photo.id) }
        }
        .onChange(of: gesture.index, initial: true) { if gesture.isRow { pictures.look(at: gesture.index, of: holding.photos) } }
        .onDisappear { pictures.stop() }
        .task(id: photo.id) {
            // Long enough to have looked at it, not just slid past.
            try? await Task.sleep(for: .milliseconds(250))
            if !Task.isCancelled { model.saw(photo.id) }
        }
        .accessibilityIdentifier("hold")
    }

    private func sign(_ decision: Decision, _ symbol: String, armed: Bool) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 22, weight: .semibold))
            .foregroundStyle(armed ? .white : decision == .yes ? Color.yes : .no)
            .frame(width: HoldLayout.sign, height: HoldLayout.sign)
            .background(armed ? (decision == .yes ? Color.yesFill : .noFill) : .clear, in: .circle)
            .overlay { Circle().strokeBorder(decision == .yes ? Color.yes : .no, lineWidth: armed ? 0 : 1.5).opacity(0.6) }
    }

    private var caption: some View {
        VStack(spacing: 7) {
            HStack(spacing: 14) {
                if holding.photos.count > 1 { Text("\(gesture.index + 1) of \(holding.photos.count)").monospacedDigit() }
                // A stack shows this in its row of ticks.
                if gesture.isRow, let decision = model.decisions[photo.id] { Mark(decision: decision).font(.system(size: 17, weight: .semibold)) }
                PhotoStatus(id: photo.id)
            }
            .font(.system(size: 17, weight: .semibold))
            .lineLimit(1)
            .frame(height: 20)
            if holding.photos.count > 1, !gesture.isRow { ticks }
        }
        .foregroundStyle(.white)
    }

    private var ticks: some View {
        HStack(spacing: holding.photos.count > 60 ? 1 : 3) {
            ForEach(Array(holding.photos.enumerated()), id: \.element.id) { index, photo in
                Capsule()
                    .fill(index == gesture.index ? Color.white : model.decisions[photo.id] == .yes ? .yes : model.decisions[photo.id] == .no ? .no : Color.white.opacity(0.35))
                    .frame(maxWidth: 22)
                    .frame(height: index == gesture.index ? 8 : 4)
            }
        }
        .frame(height: 10)
        .padding(.horizontal, 16)
    }
}

/// Says that only a small copy is on the device. Nothing is downloaded.
struct CloudLabel: View {
    let id: String

    var body: some View {
        if CloudState.shared.away.contains(id) {
            Label("Original in iCloud", systemImage: "icloud")
                .accessibilityIdentifier("in iCloud")
        }
    }
}

/// Puts the held photo where the finger is not.
struct HoldLayout: Equatable {
    static let sign: CGFloat = 48
    private static let margin: CGFloat = 10
    /// Around the finger.
    private static let clear: CGFloat = 34
    private static let captionHeight: CGFloat = 37

    private(set) var photo = CGRect.zero
    private(set) var caption = CGRect.zero
    private(set) var yes = CGPoint.zero
    private(set) var no = CGPoint.zero

    init(size: CGSize, ratio: Double, finger: CGPoint) {
        let isWide = size.width > size.height
        // The signs sit where the finger would go: above and below, or beside the photo on a wide screen.
        let signs = Self.sign + Self.margin
        let area = isWide
            ? CGRect(x: Self.margin, y: Self.margin, width: size.width - 2 * Self.margin - signs, height: size.height - 2 * Self.margin)
            : CGRect(x: Self.margin, y: signs + Self.margin / 2, width: size.width - 2 * Self.margin, height: size.height - 2 * signs - Self.margin)
        let isFingerRight = finger.x > size.width / 2
        if isWide {
            let x = isFingerRight ? size.width - Self.margin - Self.sign / 2 : Self.margin + Self.sign / 2
            yes = CGPoint(x: x, y: area.minY + Self.sign / 2)
            no = CGPoint(x: x, y: area.maxY - Self.sign / 2)
        } else {
            yes = CGPoint(x: size.width / 2, y: Self.sign / 2 + Self.margin / 2)
            no = CGPoint(x: size.width / 2, y: size.height - Self.sign / 2 - Self.margin / 2)
        }
        let space = isWide && !isFingerRight ? area.offsetBy(dx: signs, dy: 0) : area

        func fit(_ rect: CGRect) -> CGSize {
            let height = max(0, min(rect.height - Self.captionHeight, rect.width / ratio))
            return CGSize(width: height * ratio, height: height)
        }
        // Above, below, left and right of the finger: the one with the largest photo wins.
        let free = [
            CGRect(x: space.minX, y: space.minY, width: space.width, height: finger.y - Self.clear - space.minY),
            CGRect(x: space.minX, y: finger.y + Self.clear, width: space.width, height: space.maxY - finger.y - Self.clear),
            CGRect(x: space.minX, y: space.minY, width: finger.x - Self.clear - space.minX, height: space.height),
            CGRect(x: finger.x + Self.clear, y: space.minY, width: space.maxX - finger.x - Self.clear, height: space.height),
        ]
        let best = free.max { fit($0).height < fit($1).height }!
        // Never under seven tenths of what the screen allows: a photo too small to judge is worse than a finger on its edge.
        let largest = fit(space), clear = fit(best)
        let shown = clear.height >= largest.height * 0.7 ? clear : CGSize(width: largest.width * 0.7, height: largest.height * 0.7)
        let x = min(max(best.midX, space.minX + shown.width / 2), space.maxX - shown.width / 2)
        let block = shown.height + Self.captionHeight
        let isAbove = best.minY == space.minY
        // Upright, the photo goes to the far end, away from the hand. Sideways it stands in the middle.
        let y = isWide ? space.midY - block / 2 : isAbove ? max(space.minY, min(best.maxY - block, space.minY + (space.height - block) / 2)) : min(space.maxY - block, max(best.minY, space.midY - block / 2))
        photo = CGRect(x: x - shown.width / 2, y: y, width: shown.width, height: shown.height)
        let captionWidth = max(shown.width, min(space.width, 300))
        let captionX = min(max(x, space.minX + captionWidth / 2), space.maxX - captionWidth / 2)
        caption = CGRect(x: captionX - captionWidth / 2, y: photo.maxY, width: captionWidth, height: Self.captionHeight)
    }
}

private struct HeldPhoto: View {
    let photo: Photo
    /// With the photo it is of, so that the last one never stands in for the next.
    @State private var loaded: (photo: Photo, image: UIImage)?

    var body: some View {
        Color.white.opacity(0.08)
            .overlay {
                // The copy at hand shows at once, so sliding never waits.
                if let image = loaded.flatMap({ $0.photo == photo ? $0.image : nil }) ?? ImageLoader.shared.ready(photo.id) { Image(uiImage: image).resizable() }
            }
            .clipShape(.rect(cornerRadius: 10, style: .continuous))
            .task(id: photo) {
                let photo = photo
                let request = ImageLoader.shared.load(photo.id, .preview) { loaded = (photo, $0) }
                // A photo slid past makes room for the one in view.
                while !Task.isCancelled { try? await Task.sleep(for: .seconds(60)) }
                ImageLoader.shared.cancel(request)
            }
    }
}
