import SwiftUI
import UIKit

/// The post taking shape: the picks in order, at the crop a carousel uses.
struct PostPanel: View {
    @Environment(PocketModel.self) private var model
    let picks: [String]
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
                    Button("Add to Album", action: album).buttonStyle(.glass).controlSize(.large).accessibilityIdentifier("imported picks")
                    ShareButton(count: shared, action: share).buttonStyle(.glass).controlSize(.large)
                }
            } else if picks.isEmpty {
                ContentUnavailableView("No Picks", systemImage: "checkmark.circle")
            } else {
                HStack(alignment: .firstTextBaseline) {
                    PickCount(count: picks.count, isPost: !isImport).font(.title3.weight(.semibold)).dynamicTypeSize(...DynamicTypeSize.accessibility2)
                    Spacer()
                    if picks.count > Carousel.limit, !isImport {
                        Text("\(picks.count - Carousel.limit) too many for a carousel").font(.subheadline).foregroundStyle(Color.no)
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 10)
                .accessibilityElement(children: .combine)
                PicksView(picks: picks, limit: isImport ? .max : Carousel.limit, reorder: { ids in model.change { $0.reorder(ids) } },
                          remove: { id in model.change { $0.mark([id], nil) } })
                    .ignoresSafeArea(edges: .bottom)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .safeAreaInset(edge: .bottom) {
            if !picks.isEmpty {
                let button = Button(action: act) { Text(!isImport ? "Add to Album" : importCount > 0 ? "Import \(importCount)" : "Import").font(.headline).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6).frame(maxWidth: .infinity).padding(.vertical, 6) }
                HStack(spacing: 8) {
                    ShareButton(count: shared, action: share).labelStyle(.iconOnly).font(.headline)
                        .buttonStyle(.glass).buttonBorderShape(.circle).controlSize(.large)
                    Group { if isImport { button.accessibilityIdentifier("import picks") } else { button } }
                        .buttonStyle(.glassProminent)
                        .tint(.louppeFilledAccent)
                }
                    .padding(.horizontal, 16).padding(.vertical, 8)
                    .dynamicTypeSize(...DynamicTypeSize.accessibility2)
            }
        }
        .background(Color(uiColor: .systemBackground))
    }
}

/// The picks as a grid that can be put in order by dragging.
struct PicksView: UIViewControllerRepresentable {
    let picks: [String]
    /// How many fit into a carousel.
    var limit = Carousel.limit
    var reorder: ([String]) -> Void
    var remove: (String) -> Void

    func makeUIViewController(context: Context) -> PicksController { PicksController() }

    func updateUIViewController(_ controller: PicksController, context: Context) {
        controller.reorder = reorder
        controller.remove = remove
        controller.limit = limit
        controller.show(picks)
    }
}

final class PicksController: UICollectionViewController {
    var reorder: ([String]) -> Void = { _ in }
    var remove: (String) -> Void = { _ in }
    var limit = Carousel.limit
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
        collectionView.backgroundColor = .systemBackground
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
        self.edits = edits
        self.picks = picks
        collectionView.reloadData()
    }

    @objc private func drag(_ press: UILongPressGestureRecognizer) {
        let point = press.location(in: collectionView)
        switch press.state {
        case .began:
            guard let index = collectionView.indexPathForItem(at: point), collectionView.beginInteractiveMovementForItem(at: index) else { return }
            impact.impactOccurred()
            UIView.animate(withDuration: 0.15) { self.collectionView.cellForItem(at: index)?.transform = CGAffineTransform(scaleX: 1.08, y: 1.08) }
        case .changed: collectionView.updateInteractiveMovementTargetPosition(point)
        case .ended: collectionView.endInteractiveMovement(); refreshNumbers()
        default: collectionView.cancelInteractiveMovement(); refreshNumbers()
        }
    }

    private func refreshNumbers() {
        for index in collectionView.indexPathsForVisibleItems {
            guard let cell = collectionView.cellForItem(at: index) as? PickCell else { continue }
            UIView.animate(withDuration: 0.15) { cell.transform = .identity }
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
        cell.show(id, number: item + 1, isOver: item >= limit) { [weak self] in self?.remove(id) }
        var actions: [UIAccessibilityCustomAction] = []
        if item > 0 { actions.append(.init(name: "Move earlier") { [weak self] _ in self?.move(item, to: item - 1); return true }) }
        if item < picks.count - 1 { actions.append(.init(name: "Move later") { [weak self] _ in self?.move(item, to: item + 1); return true }) }
        actions.append(.init(name: "Remove") { [weak self] _ in self?.remove(id); return true })
        cell.accessibilityCustomActions = actions
        cell.accessibilityLabel = "Pick \(item + 1) of \(picks.count)"
    }

    override func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { picks.count }

    override func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "pick", for: indexPath) as! PickCell
        configure(cell, at: indexPath.item)
        return cell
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

    func show(_ id: String, number: Int, isOver: Bool, remove: @escaping () -> Void) {
        self.remove = remove
        self.number.text = "\(number)"
        self.number.backgroundColor = isOver ? .noFill : UIColor.black.withAlphaComponent(0.55)
        picture.alpha = isOver ? 0.45 : 1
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
