import Foundation

/// One decode lane for unpromoted neighbour work. Callers guard it with their
/// own lock. The owner stays referenced until it exits, so its identifier
/// cannot be reused; parked work runs in arrival order once admitted.
struct PrefetchLane<Request> {
    private var owner: BlockOperation?
    private var parked: [(request: Request, operation: BlockOperation)] = []

    /// True when `operation` holds the lane; otherwise it is parked.
    mutating func claim(_ request: Request, _ operation: BlockOperation) -> Bool {
        if owner == nil || owner === operation {
            owner = operation
            return true
        }
        if !parked.contains(where: { $0.operation === operation }) { parked.append((request, operation)) }
        return false
    }

    /// Retires `operation` from the lane or the parked list. Freeing the
    /// lane hands it to the oldest parked work that is still live.
    mutating func release(
        _ operation: ObjectIdentifier,
        isLive: (Request, BlockOperation) -> Bool
    ) -> (Request, BlockOperation)? {
        guard let current = owner, ObjectIdentifier(current) == operation else {
            parked.removeAll { ObjectIdentifier($0.operation) == operation }
            return nil
        }
        owner = nil
        while !parked.isEmpty {
            let next = parked.removeFirst()
            if isLive(next.request, next.operation) {
                owner = next.operation
                return next
            }
        }
        return nil
    }

    var isHeld: Bool { owner != nil }
    var parkedCount: Int { parked.count }
}
