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
    /// How many shots of a stack are out, while others are not.
    private let out = UILabel()
    private let cloud = UIImageView(image: UIImage(systemName: "icloud", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)))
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
        out.textColor = .white
        out.textAlignment = .center
        out.font = .systemFont(ofSize: 12, weight: .semibold)
        out.backgroundColor = UIColor.black.withAlphaComponent(0.55)
        out.clipsToBounds = true
        cloud.tintColor = .white
        cloud.contentMode = .center
        cloud.layer.shadowColor = UIColor.black.cgColor
        cloud.layer.shadowOpacity = 0.6
        cloud.layer.shadowRadius = 2
        cloud.layer.shadowOffset = .zero
        for view in [picture, countShade, count, out, cloud, ring, border] { contentView.addSubview(view) }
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
        let mirrored = effectiveUserInterfaceLayoutDirection == .rightToLeft
        let outSize = CGSize(width: out.intrinsicContentSize.width + 12, height: out.intrinsicContentSize.height + 4)
        out.frame = CGRect(x: mirrored ? bounds.maxX - outSize.width - 5 : 5, y: bounds.maxY - outSize.height - 5, width: outSize.width, height: outSize.height)
        out.layer.cornerRadius = outSize.height / 2
        cloud.frame = CGRect(x: mirrored ? bounds.maxX - 28 : 2, y: 2, width: 26, height: 22)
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
        return ["yes": symbol("checkmark.circle.fill", [.white, .yesFill]), "no": symbol("xmark.circle.fill", [.white, .noFill]), "none": symbol("circle", [UIColor.white.withAlphaComponent(0.9)])]
    }()

    private static func crossed(_ count: Int) -> NSAttributedString {
        let cross = NSTextAttachment(image: UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 9, weight: .heavy))!.withTintColor(.white))
        let text = NSMutableAttributedString(attachment: cross)
        text.append(NSAttributedString(string: " \(count)"))
        return text
    }

    /// A short ring of light, so the eye finds what an undo changed.
    func flash() {
        let light = UIView(frame: contentView.bounds)
        light.layer.borderColor = UIColor.white.cgColor
        light.layer.borderWidth = 5
        light.isUserInteractionEnabled = false
        contentView.addSubview(light)
        UIView.animate(withDuration: 0.6, delay: 0.5, options: .curveEaseIn) { light.alpha = 0 } completion: { _ in light.removeFromSuperview() }
    }

    func show(_ stack: Stack, decisions: Decisions, pixels: Int, isFocused: Bool) {
        let cover = stack.cover(decisions)
        let decision = stack.decision(decisions)
        // An edit in Photos keeps the name of a photo and changes its version.
        let version = "\(cover.id) \(PhotoEdits.shared.count[cover.id, default: 0])"
        if shown != version {
            ImageLoader.shared.cancel(request)
            shown = version
            picture.image = ImageLoader.shared.readyTile(cover.id)
            request = ImageLoader.shared.load(cover.id, .tile(pixels)) { [weak self] image in
                if self?.shown == version { self?.picture.image = image }
            }
        }
        cloud.isHidden = !CloudState.shared.away.contains(cover.id)
        CloudState.shared.check(cover.id) { [weak self] isAway in
            guard let self, self.shown == version, self.cloud.isHidden == isAway else { return }
            self.cloud.isHidden = !isAway
            self.accessibilityValue = [self.accessibilityValue, isAway ? "only in iCloud" : nil].compactMap { $0 }.joined(separator: ", ")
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
        let outs = stack.photos.count { decisions[$0.id] == .no }
        out.isHidden = outs == 0 || outs == stack.count || bounds.width < 60
        out.attributedText = Self.crossed(outs)
        border.layer.borderColor = (isFocused ? UIColor.louppeAccent : .yesFill).resolvedColor(with: traitCollection).cgColor

        let when = cover.when(.dateTime.day().month(.wide).hour().minute())
        accessibilityLabel = stack.count == 1 ? "Photo, \(when)" : "Stack of \(stack.count) photos, \(when)"
        accessibilityValue = [kept > 1 ? "\(kept) marked Yes" as String? : decision.name, outs > 0 && outs < stack.count ? "\(outs) marked No" : nil,
                              cloud.isHidden ? nil : "only in iCloud"].compactMap { $0 }.joined(separator: ", ")
        accessibilityIdentifier = "tile"
        accessibilityCustomActions = [GridAction.yes, .no, .clear].filter {
            switch $0 {
            case .yes: decision != .yes
            case .no: decision != .no
            default: decision != nil
            }
        }.map { action in
            UIAccessibilityCustomAction(name: stack.count > 1 ? action.nameInStack : action.name) { [weak self] _ in self?.perform?(action); return true }
        }
        setNeedsLayout()
    }
}

/// What a tile can be told. Marks are about the shot it shows, never about shots behind it.
enum GridAction {
    case open, yes, no, clear

    var nameInStack: String {
        switch self {
        case .open: "Open"
        case .yes: "Mark this shot Yes"
        case .no: "Mark this shot No"
        case .clear: "Clear this shot’s mark"
        }
    }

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
    /// A line beside the first heading, and what a tap on it does.
    struct Note: Equatable {
        var text: String
        static func == (a: Note, b: Note) -> Bool { a.text == b.text }
        var action: () -> Void
    }

    private let label = UILabel()
    private let button = UIButton(type: .system)
    private var note: Note?

    override init(frame: CGRect) {
        super.init(frame: frame)
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.7
        label.accessibilityTraits = .header
        button.accessibilityIdentifier = "hidden"
        button.setTitleColor(.louppeAccent, for: .normal)
        button.titleLabel?.adjustsFontSizeToFitWidth = true
        button.addAction(UIAction { [weak self] _ in self?.note?.action() }, for: .touchUpInside)
        addSubview(label)
        addSubview(button)
    }

    required init?(coder: NSCoder) { fatalError() }

    static var font: UIFont { UIFontMetrics(forTextStyle: .headline).scaledFont(for: .systemFont(ofSize: 17, weight: .semibold), maximumPointSize: 34) }
    private static var noteFont: UIFont { UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: .systemFont(ofSize: 15), maximumPointSize: 30) }
    static var height: CGFloat { ceil(font.lineHeight) + 28 }
    /// With large text the note needs a line of its own.
    static func extra(for note: Note?, _ traits: UITraitCollection) -> CGFloat {
        note != nil && traits.preferredContentSizeCategory.isAccessibilityCategory ? ceil(noteFont.lineHeight) + 16 : 0
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let area = bounds.inset(by: safeAreaInsets).insetBy(dx: 16, dy: 0)
        let line = ceil(label.font.lineHeight)
        label.frame = CGRect(x: area.minX, y: bounds.maxY - line - 8, width: area.width, height: line)
        guard !button.isHidden else { return }
        let size = button.titleLabel!.sizeThatFits(area.size), height = max(44, size.height)
        let isMirrored = effectiveUserInterfaceLayoutDirection == .rightToLeft
        if traitCollection.preferredContentSizeCategory.isAccessibilityCategory {
            button.frame = CGRect(x: isMirrored ? area.maxX - size.width : area.minX, y: 4, width: min(size.width, area.width), height: height)
        } else {
            button.frame = CGRect(x: isMirrored ? area.minX : area.maxX - size.width, y: label.frame.midY - height / 2, width: size.width, height: height)
            label.frame.size.width -= size.width + 12
            if isMirrored { label.frame.origin.x += size.width + 12 }
        }
    }

    func show(_ title: String, note: Note?) {
        self.note = note
        label.font = Self.font
        label.text = title
        button.isHidden = note == nil
        button.titleLabel?.font = Self.noteFont
        button.setTitle(note?.text, for: .normal)
        setNeedsLayout()
    }
}
