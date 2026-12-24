import Foundation

/// The photos marked Yes on one card, and what is left to import of them.
@MainActor struct CardPost {
    let session: CardSession
    /// In post order.
    let picks: [String]
    /// Marked Yes and not in the library.
    let open: [CardPhoto]
    /// Marked Yes and in the library, by their names there.
    let assets: [String]

    init(_ session: CardSession, model: PocketModel) {
        self.session = session
        picks = model.picks(in: Set(session.shots.keys))
        let imported = model.cards.importer.imported
        open = picks.filter { imported[$0] == nil }.compactMap { session.shots[$0] }
        assets = picks.compactMap { imported[$0] }
    }

    var hasPairs: Bool { open.contains(where: \.isPair) }
    var bytes: (ImportParts) -> Int64 { { Importer.bytes(open, $0) } }

    enum Block: Equatable { case nothing, disconnected, space(needed: Int64, free: Int64) }

    /// Why the import cannot start, if it cannot.
    func block(_ parts: ImportParts, free: Int64) -> Block? {
        if open.isEmpty { return .nothing }
        if session.card == nil { return .disconnected }
        let needed = bytes(parts) + Importer.reserve
        return free < needed ? .space(needed: needed, free: free) : nil
    }
}
