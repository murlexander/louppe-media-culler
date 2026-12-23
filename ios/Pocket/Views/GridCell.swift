import Photos
import UIKit

final class GridCell: UICollectionViewCell {
    /// The mark in the corner is offered only while a thumb can hit it.
    static let smallestMarkable: CGFloat = 84

    private let picture = UIImageView()
    private let ring = UIImageView()
    private let count = UILabel()
    private let countShade = UIView()
    private let border = UIView()
    private var request: PHImageRequestID?
    private var shown: String?

    var perform: ((GridAction) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.clipsToBounds = true
        picture.contentMode = .scaleAspectFill
        picture.clipsToBounds = true
        picture.backgroundColor = .secondarySystemFill
        ring.contentMode = .center
        ring.layer.shadowColor = UIColor.black.cgColor
        ring.layer.shadowOpacity = 0.35
        ring.layer.shadowRadius = 2
        ring.layer.shadowOffset = .zero
        countShade.backgroundColor = UIColor.black.withAlphaComponent(0.55)
        countShade.layer.cornerCurve = .continuous
        count.textColor = .white
        count.textAlignment = .center
        count.adjustsFontForContentSizeCategory = false
        border.isUserInteractionEnabled = false
        border.layer.borderWidth = 0
        for view in [picture, countShade, count, ring, border] { contentView.addSubview(view) }
        isAccessibilityElement = true
        accessibilityTraits = [.image, .button]
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        let bounds = contentView.bounds
        picture.frame = bounds
        border.frame = bounds
        ring.frame = CGRect(x: effectiveUserInterfaceLayoutDirection == .rightToLeft ? 0 : bounds.maxX - 34, y: bounds.maxY - 34, width: 34, height: 34)
        let size = count.intrinsicContentSize
        let badge = CGSize(width: max(size.width + 10, size.height + 4), height: size.height + 4)
        countShade.frame = CGRect(x: effectiveUserInterfaceLayoutDirection == .rightToLeft ? 5 : bounds.maxX - badge.width - 5, y: 5, width: badge.width, height: badge.height)
        countShade.layer.cornerRadius = badge.height / 2
        count.frame = countShade.frame
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        ImageLoader.shared.cancel(request)
        request = nil
        shown = nil
        picture.image = nil
    }

    private static let symbols: [String: UIImage] = {
        func symbol(_ name: String, _ colors: [UIColor]) -> UIImage {
            let configuration = UIImage.SymbolConfiguration(pointSize: 20, weight: .medium)
                .applying(UIImage.SymbolConfiguration(paletteColors: colors))
            return UIImage(systemName: name, withConfiguration: configuration)!
        }
        return ["yes": symbol("checkmark.circle.fill", [.white, .yes]), "no": symbol("xmark.circle.fill", [.white, .no]), "none": symbol("circle", [UIColor.white.withAlphaComponent(0.9)])]
    }()

    func show(_ stack: Stack, decisions: Decisions, pixels: Int, isFocused: Bool) {
        let cover = stack.cover(decisions)
        let decision = stack.decision(decisions)
        if shown != cover.id {
            ImageLoader.shared.cancel(request)
            shown = cover.id
            picture.image = ImageLoader.shared.readyTile(cover.id)
            request = ImageLoader.shared.load(cover.id, .tile(pixels)) { [weak self] image in
                if self?.shown == cover.id { self?.picture.image = image }
            }
        }
        let markable = bounds.width >= Self.smallestMarkable
        ring.image = switch decision {
        case .yes: Self.symbols["yes"]
        case .no: Self.symbols["no"]
        case nil: markable ? Self.symbols["none"] : nil
        }
        picture.alpha = decision == .no ? 0.3 : 1
        let kept = stack.photos.count { decisions[$0.id] == .yes }
        count.isHidden = stack.count == 1
        countShade.isHidden = stack.count == 1
        count.font = .systemFont(ofSize: bounds.width < 60 ? 10 : 12, weight: .semibold)
        count.text = kept > 1 ? "\(kept)/\(stack.count)" : "\(stack.count)"
        border.layer.borderWidth = isFocused ? 4 : decision == .yes ? 3 : 0
        border.layer.borderColor = (isFocused ? UIColor.louppeAccent : .yes).resolvedColor(with: traitCollection).cgColor

        let when = cover.date.formatted(.dateTime.day().month(.wide).hour().minute())
        accessibilityLabel = stack.count == 1 ? "Photo, \(when)" : "Stack of \(stack.count) photos, \(when)"
        accessibilityValue = kept > 1 ? "\(kept) marked Yes" : decision.name
        accessibilityIdentifier = "tile"
        accessibilityCustomActions = [GridAction.yes, .no, .clear].filter {
            switch $0 {
            case .yes: decision != .yes
            case .no: decision != .no
            default: decision != nil
            }
        }.map { action in
            UIAccessibilityCustomAction(name: action.name) { [weak self] _ in self?.perform?(action); return true }
        }
        setNeedsLayout()
    }
}

enum GridAction {
    case open, yes, no, clear

    var name: String {
        switch self {
        case .open: "Open"
        case .yes: "Mark Yes"
        case .no: "Mark No"
        case .clear: "Clear mark"
        }
    }
}

final class DayHeader: UICollectionReusableView {
    private let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        label.font = Self.font
        label.adjustsFontForContentSizeCategory = true
        label.numberOfLines = 2
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor, constant: 16),
            label.trailingAnchor.constraint(lessThanOrEqualTo: safeAreaLayoutGuide.trailingAnchor, constant: -16),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8)])
        isAccessibilityElement = true
        accessibilityTraits = .header
    }

    required init?(coder: NSCoder) { fatalError() }

    static var font: UIFont { UIFontMetrics(forTextStyle: .headline).scaledFont(for: .systemFont(ofSize: 17, weight: .semibold), maximumPointSize: 34) }
    static var height: CGFloat { ceil(font.lineHeight) + 28 }

    func show(_ day: Date) {
        label.text = day.formatted(.dateTime.weekday(.wide).day().month(.wide))
        accessibilityLabel = label.text
    }
}
