import UIKit

final class GridCell: UICollectionViewCell {
    /// The mark in the corner is offered only while a thumb can hit it.
    static let smallestMarkable: CGFloat = 84

    private let picture = UIImageView()
    private let ring = UIImageView()
    private var ringSide: CGFloat = 34
    private let count = UILabel()
    private let countShade = UIView()
    private let border = UIView()
    /// How many shots of a stack are out, while others are not.
    private let out = UILabel()
    /// Which file of a shot this is, or which one is marked Yes where the shot is one photo.
    private let file = UILabel()
    private var isFileBesideMark = false
    private let cloud = UIImageView(image: UIImage(systemName: "icloud", withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold)))
    private var request: ImageLoader.Request?
    private var shown: String?

    /// All that the tile was drawn from. The same again draws nothing.
    private struct Face: Equatable {
        var stack: Stack, cover: Photo, size: ImageLoader.Size, edits: Int
        var decision: Decision?, kept: Int, outs: Int, onlyYes: CardFile.Kind?
        var isWhole: Bool, isFocused: Bool, card: CardState?, width: CGFloat
        var style: UIUserInterfaceStyle, contrast: UIAccessibilityContrast
    }
    private var face: Face?

    var perform: ((GridAction) -> Void)?

    /// The picture it shows, for the flight to the viewer.
    var image: UIImage? { picture.image }
    /// Its photo is on its way to the viewer or back, and the tile shows nothing meanwhile.
    var isLifted: Bool {
        get { contentView.isHidden }
        set { if contentView.isHidden != newValue { contentView.isHidden = newValue } }
    }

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
        file.textColor = .white
        file.textAlignment = .center
        file.clipsToBounds = true
        cloud.tintColor = .white
        cloud.contentMode = .center
        cloud.backgroundColor = countShade.backgroundColor
        cloud.clipsToBounds = true
        for view in [picture, countShade, count, out, cloud, ring, file, border] { contentView.addSubview(view) }
        isAccessibilityElement = true
        accessibilityTraits = [.image, .button]
        accessibilityIdentifier = "tile"
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        let bounds = contentView.bounds
        picture.frame = bounds
        border.frame = bounds
        ring.frame = CGRect(x: effectiveUserInterfaceLayoutDirection == .rightToLeft ? 0 : bounds.maxX - ringSide, y: bounds.maxY - ringSide, width: ringSide, height: ringSide)
        let mirrored = effectiveUserInterfaceLayoutDirection == .rightToLeft
        // Text has to be measured, and most tiles show none.
        if !count.isHidden {
            let size = count.intrinsicContentSize
            let badge = CGSize(width: max(size.width + 10, size.height + 4), height: size.height + 4)
            countShade.frame = CGRect(x: mirrored ? 5 : bounds.maxX - badge.width - 5, y: 5, width: badge.width, height: badge.height)
            countShade.layer.cornerRadius = badge.height / 2
            count.frame = countShade.frame
        }
        if !out.isHidden {
            let outSize = CGSize(width: out.intrinsicContentSize.width + 12, height: out.intrinsicContentSize.height + 4)
            out.frame = CGRect(x: mirrored ? bounds.maxX - outSize.width - 5 : 5, y: bounds.maxY - outSize.height - 5, width: outSize.width, height: outSize.height)
            out.layer.cornerRadius = outSize.height / 2
        }
        if !file.isHidden {
            let fileSize = CGSize(width: file.intrinsicContentSize.width + 8, height: file.intrinsicContentSize.height + 3)
            // Beside the mark where there is room, above it where there is not.
            let isTight = bounds.width < Self.smallestMarkable || !out.isHidden
            let end = isFileBesideMark ? (isTight ? bounds.maxX - 5 : bounds.maxX - ringSide + 3) : 5 + fileSize.width
            let top = isFileBesideMark && isTight ? bounds.maxY - ringSide + 2 - fileSize.height : isFileBesideMark ? bounds.maxY - ringSide / 2 - fileSize.height / 2 : bounds.maxY - fileSize.height - 5
            file.frame = CGRect(x: mirrored ? bounds.maxX - end : end - fileSize.width, y: top, width: fileSize.width, height: fileSize.height)
            file.layer.cornerRadius = fileSize.height / 2
        }
        // The smallest tiles have a stack's count close by.
        let label = bounds.width < 60 ? CGSize(width: 20, height: 16) : CGSize(width: 28, height: 20)
        cloud.frame = CGRect(x: mirrored ? bounds.maxX - label.width - 5 : 5, y: 5, width: label.width, height: label.height)
        cloud.layer.cornerRadius = label.height / 2
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        ImageLoader.shared.cancel(request)
        request = nil
        if let face { CloudState.shared.leave(face.cover.id) }
        shown = nil
        face = nil
        picture.image = nil
        for layer in [layer, picture.layer, ring.layer, border.layer] { layer.removeAllAnimations() }
    }

    /// The pointer becomes a circle around the ring. Over the photo it stays as it is, and the photo lights up.
    func pointer(onRing: Bool) -> UIPointerStyle {
        let look = UIPreviewParameters()
        look.backgroundColor = .clear
        guard onRing else {
            look.visiblePath = UIBezierPath(rect: contentView.bounds)
            return UIPointerStyle(effect: .hover(UITargetedPreview(view: contentView, parameters: look), preferredTintMode: .overlay, prefersShadow: false, prefersScaledContent: false))
        }
        look.visiblePath = UIBezierPath(ovalIn: ring.bounds)
        return UIPointerStyle(effect: .highlight(UITargetedPreview(view: ring, parameters: look)))
    }

    private static let symbols = symbols(20), largeSymbols = symbols(28)

    private static func symbols(_ size: CGFloat) -> [String: UIImage] {
        func symbol(_ name: String, _ colors: [UIColor]) -> UIImage {
            let configuration = UIImage.SymbolConfiguration(pointSize: size, weight: .medium)
                .applying(UIImage.SymbolConfiguration(paletteColors: colors))
            return UIImage(systemName: name, withConfiguration: configuration)!
        }
        return ["yes": symbol("checkmark.circle.fill", [.white, .yesFill]), "no": symbol("xmark.circle.fill", [.white, .noFill]), "none": symbol("circle", [UIColor.white.withAlphaComponent(0.9)])]
    }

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
        UIView.animate(withDuration: 0.4, delay: 0.45, options: .curveEaseIn) { light.alpha = 0 } completion: { _ in light.removeFromSuperview() }
    }

    /// The length of a video, in the place where a stack says how many of its shots are out.
    private static func length(_ photo: Photo, isShort: Bool) -> NSAttributedString {
        let play = NSTextAttachment(image: UIImage(systemName: "play.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 9, weight: .heavy))!.withTintColor(.white))
        let text = NSMutableAttributedString(attachment: play)
        if let duration = photo.duration, !isShort { text.append(NSAttributedString(string: " " + CardWords.length(duration))) }
        return text
    }

    /// What only photos on a card can be.
    enum CardState { case imported, unreadable }

    /// An arrow into a tray, as iOS draws saving. A check would read as Yes.
    static let importedSymbol = "square.and.arrow.down.fill"

    private static func sign(_ name: String) -> UIImage? { UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold)) }
    private static let importedSign = sign(importedSymbol), unreadableSign = sign("exclamationmark.triangle.fill"), cloudSign = sign("icloud")

    /// Imported stands on the app's colour, so that a look over the grid finds what is done.
    private func show(_ state: CardState?) {
        cloud.image = switch state {
        case .imported: Self.importedSign
        case .unreadable: Self.unreadableSign
        case nil: Self.cloudSign
        }
        cloud.backgroundColor = state == .imported ? .louppeFilledAccent : countShade.backgroundColor
        cloud.isHidden = state == nil
    }

    /// `isWhole` is for a photo that has the row for itself.
    func show(_ stack: Stack, decisions: Decisions, size: ImageLoader.Size, isWhole: Bool = false, isFocused: Bool, card: CardState? = nil) {
        let cover = stack.cover(decisions)
        let decision = stack.decision(decisions)
        let kept = stack.photos.count { decisions[$0.id] == .yes }, outs = stack.photos.count { decisions[$0.id] == .no }
        let onlyYes = decisions.onlyYes(of: cover.id), edits = PhotoEdits.shared.count[cover.id, default: 0]
        let new = Face(stack: stack, cover: cover, size: size, edits: edits, decision: decision, kept: kept, outs: outs, onlyYes: onlyYes, isWhole: isWhole, isFocused: isFocused,
                       card: card, width: bounds.width, style: traitCollection.userInterfaceStyle, contrast: traitCollection.accessibilityContrast)
        // A mark asks every tile in view, and mostly one of them has changed.
        guard new != face else { return checkCloud(cover.id) }
        let isMarked = face?.cover.id == cover.id && face?.decision != decision && face?.width == bounds.width && window != nil
        let oldRing = ring.image, oldAlpha = picture.alpha, oldBorder = border.layer.borderWidth
        face = new
        // An edit in Photos keeps the name of a photo and changes its version. Larger tiles need a larger picture.
        let version = "\(cover.id) \(edits) \(size)"
        if shown != version {
            ImageLoader.shared.cancel(request)
            shown = version
            picture.image = isWhole ? ImageLoader.shared.ready(cover.id) : ImageLoader.shared.readyTile(cover.id)
            request = ImageLoader.shared.load(cover.id, size) { [weak self] image in
                if self?.shown == version { self?.picture.image = image }
            }
        }
        show(card)
        checkCloud(cover.id)
        let markable = bounds.width >= Self.smallestMarkable
        let symbols = isWhole ? Self.largeSymbols : Self.symbols
        ringSide = isWhole ? 50 : 34
        ring.image = switch decision {
        case .yes: symbols["yes"]
        case .no: symbols["no"]
        case nil: markable ? symbols["none"] : nil
        }
        picture.alpha = decision == .no ? 0.3 : 1
        count.isHidden = stack.count == 1
        countShade.isHidden = stack.count == 1
        count.font = .systemFont(ofSize: bounds.width < 60 ? 10 : 12, weight: .semibold)
        count.text = kept > 1 ? "\(kept)/\(stack.count)" : "\(stack.count)"
        border.layer.borderWidth = isFocused ? 4 : decision == .yes ? 3 : 0
        out.isHidden = outs == 0 || outs == stack.count || bounds.width < 60
        if !out.isHidden { out.attributedText = Self.crossed(outs) }
        // Beside a mark, a narrow tile has room for the sign of a video and not for its length.
        if stack.count == 1, cover.isVideo, bounds.width >= 60 { out.isHidden = false; out.attributedText = Self.length(cover, isShort: decision != nil && bounds.width < Self.smallestMarkable) }
        let kind = CardPhoto.kind(of: cover.id), name = Self.fileName(new)
        file.isHidden = name == nil || kind != nil && !out.isHidden
        file.text = name
        file.font = .systemFont(ofSize: bounds.width < 60 ? 8 : 10, weight: .semibold)
        file.backgroundColor = onlyYes != nil ? .yesFill : UIColor.black.withAlphaComponent(0.45)
        isFileBesideMark = onlyYes != nil || bounds.width < 60 && decision != nil
        border.layer.borderColor = (isFocused ? UIColor.louppeAccent : .yesFill).resolvedColor(with: traitCollection).cgColor
        setNeedsLayout()
        if isMarked { land(from: oldRing, alpha: oldAlpha, border: oldBorder) }
    }

    /// A mark lands on its tile with a small press, and is there from the first moment.
    private func land(from image: UIImage?, alpha: CGFloat, border width: CGFloat) {
        func turn(_ layer: CALayer, _ key: String, from: Any?) {
            let turn = CABasicAnimation(keyPath: key)
            turn.fromValue = from
            turn.duration = 0.18
            turn.timingFunction = CAMediaTimingFunction(name: .easeOut)
            layer.add(turn, forKey: key)
        }
        if alpha != picture.alpha { turn(picture.layer, "opacity", from: picture.layer.presentation()?.opacity ?? Float(alpha)) }
        if width != border.layer.borderWidth { turn(border.layer, "borderWidth", from: width) }
        guard ring.image !== image, ring.image != nil, !UIAccessibility.isReduceMotionEnabled else { return }
        let press = CASpringAnimation(perceptualDuration: 0.28, bounce: 0.35)
        press.keyPath = "transform.scale"
        press.fromValue = face?.decision == nil ? 0.85 : 0.6
        press.toValue = 1
        press.duration = press.settlingDuration
        ring.layer.add(press, forKey: "press")
    }

    /// The photos around it have changed: the tile comes from where it stood, or appears if it is new here.
    func come(from old: CGRect?) {
        guard let old else {
            let turn = CABasicAnimation(keyPath: "opacity")
            turn.fromValue = 0
            turn.duration = 0.25
            return layer.add(turn, forKey: "come")
        }
        let way = CGPoint(x: old.midX - layer.position.x, y: old.midY - layer.position.y)
        guard abs(way.x) + abs(way.y) > 0.5 else { return }
        let glide = CASpringAnimation(perceptualDuration: 0.32, bounce: 0)
        glide.keyPath = "position"
        glide.isAdditive = true
        glide.fromValue = way
        glide.toValue = CGPoint.zero
        glide.duration = glide.settlingDuration
        layer.add(glide, forKey: "come")
    }

    /// The name of the one file this is about, if it is about one.
    private static func fileName(_ face: Face) -> String? { (CardPhoto.kind(of: face.cover.id) ?? face.onlyYes).map { $0 == .raw ? "RAW" : face.cover.files?.still ?? "JPEG" } }

    private func checkCloud(_ id: String) {
        guard !CardPhoto.isOnCard(id) else { return }
        cloud.isHidden = !CloudState.shared.away.contains(id)
        CloudState.shared.check(id) { [weak self] isAway in if let self, face?.cover.id == id { cloud.isHidden = !isAway } }
    }

    // MARK: VoiceOver

    // Worked out when somebody asks, and not for every tile that scrolls by.

    override var accessibilityLabel: String? {
        get {
            guard let face else { return nil }
            let when = face.cover.when(.dateTime.day().month(.wide).hour().minute())
            guard face.stack.count == 1 else { return "Group of \(face.stack.count.formatted()) photos, \(when)" }
            return face.cover.isVideo ? "Video, \(when)" : CardPhoto.kind(of: face.cover.id) == nil ? "Photo, \(when)" : "\(Self.fileName(face)!) photo, \(when)"
        }
        set {}
    }

    override var accessibilityValue: String? {
        get {
            guard let face else { return nil }
            return [face.onlyYes != nil && face.kept == 1 ? "\(face.decision.name), only the \(Self.fileName(face)!)" as String? : face.kept > 1 ? "\(face.kept) marked Yes" : face.decision.name,
                    face.outs > 0 && face.outs < face.stack.count ? "\(face.outs) marked No" : nil,
                    face.card == .imported ? "in Photos" : face.card == .unreadable ? "can’t be read" : cloud.isHidden ? nil : "only in iCloud",
                    face.cover.isVideo ? face.cover.duration.map(CardWords.length) : nil].compactMap { $0 }.joined(separator: ", ")
        }
        set {}
    }

    override var accessibilityCustomActions: [UIAccessibilityCustomAction]? {
        get {
            guard let face else { return nil }
            return [GridAction.yes, .no, .clear, .open, .delete].filter {
                switch $0 {
                case .yes: face.decision != .yes || face.onlyYes != nil
                case .no: face.decision != .no
                case .clear: face.decision != nil
                case .open: true
                // Nothing on a card is ever deleted.
                case .delete: !CardPhoto.isOnCard(face.cover.id)
                }
            }.map { action in
                UIAccessibilityCustomAction(name: face.stack.count > 1 ? action.nameInStack : action.name) { [weak self] _ in self?.perform?(action); return true }
            }
        }
        set {}
    }
}

/// What a tile can be told. Marks are about the shot it shows, never about shots behind it.
enum GridAction {
    case open, yes, no, clear, delete

    var nameInStack: String {
        switch self {
        case .open: "Open"
        case .yes: "Mark this shot Yes"
        case .no: "Mark this shot No"
        case .clear: "Clear this shot’s mark"
        case .delete: "Delete this shot"
        }
    }

    var name: String {
        switch self {
        case .open: "Open"
        case .yes: "Mark Yes"
        case .no: "Mark No"
        case .clear: "Clear mark"
        case .delete: "Delete"
        }
    }
}
