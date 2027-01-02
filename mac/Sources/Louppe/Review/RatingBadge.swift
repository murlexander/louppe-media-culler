import SwiftUI

/// The ✓ / ✗ / undecided / Mixed decision shown on thumbnails and in the Info panel.
struct RatingBadge: View {
    @Environment(\.colorSchemeContrast) private var contrast
    static let yesSymbolColor = NSColor.black
    static let yesFillColor = NSColor.systemGreen
    static let noSymbolColor = NSColor.white
    static let noFillColor = NSColor.systemRed

    let rating: Rating
    var isMixed = false
    var size: CGFloat = 14

    var body: some View {
        Group {
            if isMixed {
                Image(systemName: "circle.lefthalf.filled")
                    .resizable().scaledToFit()
                    .foregroundStyle(Color.louppeAccent)
            } else {
                switch rating {
                case .yes:
                    Image(systemName: "checkmark.circle.fill")
                        .resizable().scaledToFit()
                        .foregroundStyle(Color(nsColor: Self.yesSymbolColor), Color(nsColor: Self.yesFillColor))
                case .no:
                    Image(systemName: "xmark.circle.fill")
                        .resizable().scaledToFit()
                        .foregroundStyle(Color(nsColor: Self.noSymbolColor), Color(nsColor: Self.noFillColor))
                case .undecided:
                    // An open ring reads as "not decided yet" without color.
                    // It stays quieter than ✓ / ✗ yet visible over photos.
                    Image(systemName: "circle")
                        .resizable().scaledToFit()
                        .fontWeight(.semibold)
                        .foregroundStyle(.white.opacity(contrast == .increased ? 1 : 0.9))
                        .mediaBadgeBackdrop(Circle(), role: .undecidedRing)
                }
            }
        }
        .font(.system(size: size, weight: .bold))
        .frame(width: size, height: size)
        .shadow(radius: 1.5)
        .accessibilityLabel(
            MediaTileAccessibility.decisionDescription(
                for: isMixed ? .mixed : ratingState
            )
        )
    }

    private var ratingState: PhotoItemRatingState {
        switch rating {
        case .yes: return .yes
        case .no: return .no
        case .undecided: return .undecided
        }
    }
}
