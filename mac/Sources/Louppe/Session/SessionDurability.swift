import Foundation

/// Which changes of the open folder are on disk. Close and Quit skip the save when
/// `isDurable`, so too high a durable generation would lose marks without a word.
/// Nothing outside can set one.
struct SessionDurability {
    private(set) var access: SessionPersistence.AccessContext?
    private(set) var generationAccessID: UUID?
    /// Rises within one opened folder.
    private(set) var changeGeneration: UInt64 = 0
    private(set) var durableGeneration: UInt64?

    init() {}

    var isDurable: Bool {
        guard let access,
              generationAccessID == access.id,
              let durableGeneration else { return false }
        return durableGeneration >= changeGeneration
    }

    /// What was just read is the discard-safe baseline; creating or repairing its
    /// sidecar is optional until something changes.
    mutating func attach(_ access: SessionPersistence.AccessContext) {
        self.access = access
        generationAccessID = access.id
        durableGeneration = 0
        changeGeneration = 0
    }

    mutating func reset() { self = SessionDurability() }

    mutating func changed() {
        if changeGeneration < UInt64.max {
            changeGeneration += 1
        }
    }

    /// A completed older save makes durable only the generation it captured, never
    /// a newer mark, and only for the access it was made with.
    mutating func saved(_ generation: UInt64, with access: SessionPersistence.AccessContext) {
        guard generationAccessID == access.id else { return }
        durableGeneration = max(durableGeneration ?? 0, generation)
    }
}
