import SwiftUI
import UIKit

extension UIColor {
    /// Louppe lavender, or the color chosen after a tip. Views find it in their traits, so a new one reaches all of them at once.
    static let louppeAccent = UIColor { traits in
        let accent = traits[AccentTrait.self], strong = traits.accessibilityContrast == .high
        return UIColor(hex: traits.userInterfaceStyle == .dark ? (strong ? accent.strongDark : accent.dark) : (strong ? accent.strongLight : accent.light))
    }
    /// Under white ink.
    static let louppeFilledAccent = UIColor { traits in
        let accent = traits[AccentTrait.self]
        return UIColor(hex: traits.userInterfaceStyle == .light && traits.accessibilityContrast != .high ? accent.light : accent.strongLight)
    }
    /// Yes and No as text or a line. At least 4.5 to 1 against white, light gray and black.
    static let yes = verdict(light: 0x1A7533, strong: 0x0F5C26, dark: 0x30D158)
    static let no = verdict(light: 0xC42B1C, strong: 0xA01B10, dark: 0xFF6961)
    /// Under white ink.
    static let yesFill = UIColor(hex: 0x1F7F3A)
    static let noFill = UIColor(hex: 0xC93025)
    /// Secondary text. The system's own is 3.4 to 1 on white.
    static let quiet = UIColor { traits in traits.userInterfaceStyle == .dark ? UIColor(white: 0.72, alpha: 1) : UIColor(white: 0.38, alpha: 1) }
    /// Around a photo that is being judged, the same in either appearance.
    static let surround = UIColor.black

    private static func verdict(light: UInt32, strong: UInt32, dark: UInt32) -> UIColor {
        UIColor { traits in UIColor(hex: traits.userInterfaceStyle == .dark ? dark : traits.accessibilityContrast == .high ? strong : light) }
    }

    convenience init(hex: UInt32) {
        self.init(red: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

extension Color {
    static let louppeAccent = Color(uiColor: .louppeAccent)
    static let louppeFilledAccent = Color(uiColor: .louppeFilledAccent)
    static let yes = Color(uiColor: .yes)
    static let no = Color(uiColor: .no)
    static let yesFill = Color(uiColor: .yesFill)
    static let noFill = Color(uiColor: .noFill)
    static let quiet = Color(uiColor: .quiet)
    /// The same on a glass sheet, which takes the gray of the photos under it.
    static let quietOnGlass = Color.primary.opacity(0.75)
    static let surround = Color(uiColor: .surround)
}

extension Decision? {
    var name: String {
        switch self {
        case .yes: "Yes"
        case .no: "No"
        case nil: "Unmarked"
        }
    }
}

/// What moves by itself moves by one spring of the system: short, and turned round at once by the next tap.
/// With Reduce Motion everything is in its place at once.
private struct Moves<Value: Equatable>: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let value: Value, duration: Double

    func body(content: Content) -> some View { content.animation(reduceMotion ? nil : .snappy(duration: duration), value: value) }
}

extension View {
    /// Whatever this value changes in the view comes, goes and rolls instead of jumping.
    func moves(with value: some Equatable) -> some View { modifier(Moves(value: value, duration: 0.25)) }
    /// A number whose digits roll. Quick enough to be read between two of five marks a second.
    func rolls(with value: some Equatable) -> some View { monospacedDigit().contentTransition(.numericText()).modifier(Moves(value: value, duration: 0.13)) }
}

/// The sign that something is done, which draws itself as it comes.
struct DrawnSymbol: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let name: String
    @State private var isDrawn = false

    var body: some View { Image(systemName: name).symbolEffect(.drawOn, isActive: !isDrawn && !reduceMotion).onAppear { isDrawn = true } }
}

extension View {
    /// The pointer of a trackpad or a mouse takes this shape over what can be tapped.
    func pointed(_ shape: some Shape, isOn: Bool = true) -> some View { contentShape(.hoverEffect, shape).hoverEffect(isEnabled: isOn) }

    /// Tab and the arrows of a keyboard reach it, and Return or Space opens it.
    func reached(isOn: Bool = true, open: @escaping () -> Void) -> some View {
        focusable(isOn).onKeyPress(keys: [.return, .space], phases: .down) { _ in open(); return .handled }
    }
}

/// A square or free picture from the library.
struct LibraryImage: View {
    let id: String
    var size: ImageLoader.Size = .tile(300)
    var fill = true
    /// A cover on Home, which is remembered for the next start.
    var cover: CoverShape?
    @State private var image: UIImage?

    var body: some View {
        let picture = image ?? cover.flatMap { CoverPack.shared.picture(for: id, $0) } ?? ImageLoader.shared.ready(id)
        Color(uiColor: .secondarySystemFill)
            .overlay {
                if let picture { Image(uiImage: picture).resizable().aspectRatio(contentMode: fill ? .fill : .fit) }
            }
            // One that had to be read fades in. One at hand is there with the rest of the screen.
            .animation(.easeOut(duration: 0.15), value: picture == nil)
            .clipped()
            .launchCover(isThere: picture != nil)
            .contentShape(.rect)
            .task(id: "\(id) \(PhotoEdits.shared.count[id, default: 0])") {
                image = nil
                guard let cover else { ImageLoader.shared.load(id, size) { image = $0 }; return }
                await ImageLoader.shared.find(id)
                guard !Task.isCancelled, ImageLoader.shared.isKnown(id), let asset = ImageLoader.shared.asset(id), !CoverPack.shared.isCurrent(asset, cover) else { return }
                if CoverPack.shared.picture(for: id, cover) == nil, ImageLoader.shared.ready(id) == nil {
                    let small = await ImageLoader.small(asset, size)
                    guard !Task.isCancelled else { return }
                    image = small
                }
                // What is there stays until there is a better one.
                let least = (image ?? CoverPack.shared.picture(for: id, cover)).map { min($0.size.width, $0.size.height) * $0.scale } ?? 0
                ImageLoader.shared.load(id, size) { if min($0.size.width, $0.size.height) * $0.scale > least { image = $0 } }
            }
            .accessibilityHidden(true)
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
