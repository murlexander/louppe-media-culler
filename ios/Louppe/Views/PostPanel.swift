import SwiftUI
import UIKit

/// The photos marked Yes, in the order an album gets them.
struct PostPanel: View {
    @Environment(LouppeModel.self) private var model
    let picks: [String]
    var videos: Set<String> = []
    let source: Source
    /// Set for photos on a card, which go into the library first.
    var isImport = false
    /// On a card: how many picks an import would bring now, how many are in the library already, and
    /// the way to an album for those.
    var importCount = 0
    var imported = 0
    /// How many photos Share takes, which are those shown here.
    var shared = 0
    var share: () -> Void = {}
    var album: () -> Void = {}
    let act: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            if picks.isEmpty, isImport, imported > 0 {
                ContentUnavailableView {
                    Label(imported == 1 ? "1 Imported" : "\(imported) Imported", systemImage: "checkmark.circle")
                } actions: {
                    Button("Add to Album", action: album).buttonStyle(.bordered).tint(.primary).controlSize(.large).accessibilityIdentifier("imported picks")
                    ShareButton(count: shared, action: share).buttonStyle(.bordered).tint(.primary).controlSize(.large)
                }
            } else if picks.isEmpty {
                ContentUnavailableView("Nothing Marked Yes", systemImage: "checkmark.circle")
            } else {
                Text(isImport ? "\(picks.count) to import" : CardWords.count(picks, videos: videos))
                    .font(.title3.weight(.semibold)).rolls(with: picks.count)
                    .dynamicTypeSize(...DynamicTypeSize.accessibility2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16).padding(.vertical, 10)
                PicksView(picks: picks, reorder: { ids in model.change { $0.reorder(ids) } },
                          remove: { id in model.change { $0.mark([id], nil) } })
                    .ignoresSafeArea(edges: .bottom)
            }
        }
        .buttonBorderShape(.capsule)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .safeAreaInset(edge: .bottom) {
            if !picks.isEmpty {
                let button = Button(action: act) { Text(!isImport ? "Add to Album" : importCount > 0 ? "Import \(importCount)" : "Import").font(.headline).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6).frame(maxWidth: .infinity).padding(.vertical, 6) }
                HStack(spacing: 8) {
                    ShareButton(count: shared, action: share).labelStyle(.iconOnly).font(.headline)
                        // The photos scroll under it.
                        .buttonStyle(.glass).buttonBorderShape(.circle).controlSize(.large)
                    Group { if isImport { button.accessibilityIdentifier("import picks") } else { button } }
                        .buttonStyle(.borderedProminent)
                        .tint(.louppeFilledAccent)
                }
                    .padding(.horizontal, 16).padding(.vertical, 8)
                    .dynamicTypeSize(...DynamicTypeSize.accessibility2)
                    .buttonBorderShape(.capsule)
            }
        }
    }
}

/// The picks as a grid that can be put in order by dragging.
struct PicksView: UIViewControllerRepresentable {
    let picks: [String]
    var reorder: ([String]) -> Void
    var remove: (String) -> Void

    func makeUIViewController(context: Context) -> PicksController { PicksController() }

    func updateUIViewController(_ controller: PicksController, context: Context) {
        controller.reorder = reorder
        controller.remove = remove
        controller.show(picks)
    }
}

final class PicksController: UICollectionViewController {
    var reorder: ([String]) -> Void = { _ in }
    var remove: (String) -> Void = { _ in }
    private var picks: [String] = []
    private var edits: [Int] = []
    private let impact = UIImpactFeedbackGenerator(style: .light)

    init() {
        let layout = UICollectionViewCompositionalLayout { _, environment in
            let columns = max(2, Int(environment.container.effectiveContentSize.width / 118))
            let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .fractionalWidth(1 / CGFloat(columns)), heightDimension: .fractionalHeight(1)))
            item.contentInsets = .init(top: 3, leading: 3, bottom: 3, trailing: 3)
            let row = NSCollectionLayoutGroup.horizontal(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .fractionalWidth(1.25 / CGFloat(columns))), subitems: [item])
            let section = NSCollectionLayoutSection(group: row)
            section.contentInsets = .init(top: 0, leading: 13, bottom: 13, trailing: 13)
            return section
        }
        super.init(collectionViewLayout: layout)
        // The controller's own recognizer waits too long and has no edge scrolling; see `drag`.
        installsStandardGestureForInteractiveMovement = false
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        // The sheet is of glass, and the panel beside the grid has its own ground.
        collectionView.backgroundColor = .clear
        collectionView.register(PickCell.self, forCellWithReuseIdentifier: "pick")
        collectionView.allowsSelection = false
        collectionView.accessibilityIdentifier = "picks"
        let press = UILongPressGestureRecognizer(target: self, action: #selector(drag))
        press.minimumPressDuration = 0.18
        collectionView.addGestureRecognizer(press)
    }

    func show(_ picks: [String]) {
        let edits = picks.map { PhotoEdits.shared.count[$0, default: 0] }
        guard picks != self.picks || edits != self.edits else { return }
        let old = self.picks, change = picks.difference(from: old)
        func take() { (self.edits, self.picks) = (edits, picks) }
        // What goes or comes makes the others close up or give way. Many at once, or another order, is a new list.
        guard change.count <= 12, change.insertions.isEmpty || change.removals.isEmpty, view.window != nil, !UIAccessibility.isReduceMotionEnabled else { take(); return collectionView.reloadData() }
        collectionView.performBatchUpdates {
            // Not before: the list first asks how many there were.
            take()
            for step in change {
                switch step {
                case .remove(let item, _, _): collectionView.deleteItems(at: [IndexPath(item: item, section: 0)])
                case .insert(let item, _, _): collectionView.insertItems(at: [IndexPath(item: item, section: 0)])
                }
            }
        }
        refreshNumbers()
    }

    @objc private func drag(_ press: UILongPressGestureRecognizer) {
        let point = press.location(in: collectionView)
        switch press.state {
        case .began:
            guard let index = collectionView.indexPathForItem(at: point), collectionView.beginInteractiveMovementForItem(at: index) else { return }
            impact.impactOccurred()
            Self.spring { self.collectionView.cellForItem(at: index)?.transform = CGAffineTransform(scaleX: 1.08, y: 1.08) }
        case .changed: collectionView.updateInteractiveMovementTargetPosition(point)
        case .ended: collectionView.endInteractiveMovement(); refreshNumbers()
        default: collectionView.cancelInteractiveMovement(); refreshNumbers()
        }
    }

    private static func spring(_ change: @escaping () -> Void) {
        UIView.animate(springDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.25, bounce: 0.15, options: .allowUserInteraction, animations: change)
    }

    private func refreshNumbers() {
        for index in collectionView.indexPathsForVisibleItems {
            guard let cell = collectionView.cellForItem(at: index) as? PickCell else { continue }
            Self.spring { cell.transform = .identity }
            configure(cell, at: index.item)
        }
    }

    private func move(_ item: Int, to target: Int) {
        var order = picks
        order.insert(order.remove(at: item), at: target)
        reorder(order)
    }

    private func configure(_ cell: PickCell, at item: Int) {
        let id = picks[item]
        cell.show(id, number: item + 1) { [weak self] in self?.remove(id) }
        var actions: [UIAccessibilityCustomAction] = []
        if item > 0 { actions.append(.init(name: "Move earlier") { [weak self] _ in self?.move(item, to: item - 1); return true }) }
        if item < picks.count - 1 { actions.append(.init(name: "Move later") { [weak self] _ in self?.move(item, to: item + 1); return true }) }
        actions.append(.init(name: "Remove") { [weak self] _ in self?.remove(id); return true })
        cell.accessibilityCustomActions = actions
        cell.accessibilityLabel = "Photo \(item + 1) of \(picks.count)"
    }

    override func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { picks.count }

    override func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "pick", for: indexPath) as! PickCell
        configure(cell, at: indexPath.item)
        return cell
    }

    /// One made ready out of view has missed what went before it since.
    override func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        if let cell = cell as? PickCell, indexPath.item < picks.count { configure(cell, at: indexPath.item) }
    }

    override func collectionView(_ collectionView: UICollectionView, moveItemAt source: IndexPath, to destination: IndexPath) {
        picks.insert(picks.remove(at: source.item), at: destination.item)
        reorder(picks)
    }
}

final class PickCell: UICollectionViewCell {
    private let picture = UIImageView()
    private let number = UILabel()
    private let button = UIButton(type: .system)
    private var version: String?
    private var remove: () -> Void = {}

    override init(frame: CGRect) {
        super.init(frame: frame)
        picture.contentMode = .scaleAspectFill
        picture.clipsToBounds = true
        picture.layer.cornerRadius = 8
        picture.layer.cornerCurve = .continuous
        picture.backgroundColor = .secondarySystemFill
        number.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
        number.textColor = .white
        number.textAlignment = .center
        number.backgroundColor = UIColor.black.withAlphaComponent(0.55)
        number.layer.cornerRadius = 11
        number.clipsToBounds = true
        var style = UIButton.Configuration.plain()
        style.image = UIImage(systemName: "xmark.circle.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 19)
            .applying(UIImage.SymbolConfiguration(paletteColors: [.white, UIColor.black.withAlphaComponent(0.55)])))
        style.contentInsets = .zero
        button.configuration = style
        button.isPointerInteractionEnabled = true
        button.addAction(UIAction { [weak self] _ in self?.remove() }, for: .touchUpInside)
        for view in [picture, number, button] { contentView.addSubview(view) }
        isAccessibilityElement = true
        accessibilityTraits = .image
        accessibilityIdentifier = "pick"
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        let bounds = contentView.bounds
        picture.frame = bounds
        let width = max(22, number.intrinsicContentSize.width + 12)
        let mirrored = effectiveUserInterfaceLayoutDirection == .rightToLeft
        number.frame = CGRect(x: mirrored ? bounds.maxX - width - 6 : 6, y: 6, width: width, height: 22)
        button.frame = CGRect(x: mirrored ? 0 : bounds.maxX - 40, y: 0, width: 40, height: 40)
    }

    func show(_ id: String, number: Int, remove: @escaping () -> Void) {
        self.remove = remove
        self.number.text = "\(number)"
        setNeedsLayout()
        let version = "\(id) \(PhotoEdits.shared.count[id, default: 0])"
        guard version != self.version else { return }
        self.version = version
        picture.image = ImageLoader.shared.ready(id)
        ImageLoader.shared.load(id, .preview) { [weak self] image in
            if self?.version == version { self?.picture.image = image }
        }
    }
}
