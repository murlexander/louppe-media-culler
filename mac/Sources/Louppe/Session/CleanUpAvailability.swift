/// Which Clean Up commands have something to do in each scope, in constant time
/// for menus. Confirmation and execution always resolve fresh physical targets,
/// never these counters.
struct CleanUpAvailability: Equatable {
    /// One byte per displayed item. Pair bits belong to the member's own index;
    /// Mixed has neither decision bit.
    private struct Facts: OptionSet {
        let rawValue: UInt8
        static let no = Facts(rawValue: 1)
        static let notYes = Facts(rawValue: 2)
        static let jpeg = Facts(rawValue: 4)
        static let raw = Facts(rawValue: 8)

        static func decision(_ state: PhotoItemRatingState) -> Facts {
            switch state {
            case .no: [.no, .notYes]
            case .undecided: .notYes
            case .yes, .mixed: []
            }
        }
    }

    private struct Tally: Equatable {
        private var no = 0, notYes = 0, jpeg = 0, raw = 0

        mutating func add(_ facts: Facts, by count: Int = 1) {
            if facts.contains(.no) { no += count }
            if facts.contains(.notYes) { notYes += count }
            if facts.contains(.jpeg) { jpeg += count }
            if facts.contains(.raw) { raw += count }
        }

        func contains(_ mode: CleanUpMode) -> Bool {
            switch mode {
            case .trashNo: no > 0
            case .keepOnlyYes: notYes > 0
            case .pairedJPEGs: jpeg > 0
            case .pairedRAWs: raw > 0
            case .selection: false // Independent of the action scope.
            }
        }
    }

    private var facts: [Facts] = []
    private var all = Tally(), filtered = Tally(), selected = Tally()
    /// Nil means that the folder scope is the whole session.
    private var isInFolderScope: [Bool]?

    /// Nothing is known between a change of the items and the next rebuild.
    var isEmpty: Bool { facts.isEmpty }

    init() {}

    init(items: [PhotoItem], jpegIndices: [Int], rawIndices: [Int],
         folderScope: [Int]?, filtered: [Int], selected: Set<Int>) {
        facts = items.map { Facts.decision($0.ratingState) }
        for index in jpegIndices { facts[index].insert(.jpeg) }
        for index in rawIndices { facts[index].insert(.raw) }
        setFolderScope(folderScope, itemCount: items.count)
        setFiltered(filtered)
        setSelected(selected)
    }

    mutating func setFolderScope(_ scope: [Int]?, itemCount: Int) {
        isInFolderScope = scope.map { scope in
            var isMember = [Bool](repeating: false, count: itemCount)
            for index in scope where isMember.indices.contains(index) { isMember[index] = true }
            return isMember
        }
        all = scope.map { tally($0) } ?? tally(facts.indices)
    }

    mutating func setFiltered(_ indices: [Int]) { filtered = tally(indices) }

    mutating func setSelected(_ indices: Set<Int>) { selected = tally(indices) }

    private func tally(_ indices: some Sequence<Int>) -> Tally {
        var result = Tally()
        for index in indices where facts.indices.contains(index) { result.add(facts[index]) }
        return result
    }

    /// A mark changes no item, so it updates only its own index and the scopes
    /// that contain it.
    mutating func setDecision(_ state: PhotoItemRatingState, at index: Int,
                              isFiltered: @autoclosure () -> Bool, isSelected: @autoclosure () -> Bool) {
        guard facts.indices.contains(index) else { return }
        let old = facts[index]
        let new = old.intersection([.jpeg, .raw]).union(.decision(state))
        guard old != new else { return }
        facts[index] = new
        if isInFolderScope?[index] ?? true { all.add(old, by: -1); all.add(new) }
        if isFiltered() { filtered.add(old, by: -1); filtered.add(new) }
        if isSelected() { selected.add(old, by: -1); selected.add(new) }
    }

    func contains(_ mode: CleanUpMode, in scope: CleanUpScope) -> Bool {
        switch scope {
        case .all: all.contains(mode)
        case .filtered: filtered.contains(mode)
        case .selected: selected.contains(mode)
        }
    }
}
