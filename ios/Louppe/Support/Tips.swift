import Observation
import StoreKit

struct Tip: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let price: String

    /// The Mac app's own products. Both apps share one App Store record, so a tip on the Mac counts here too.
    static let prefix = "com.alexandermarkin.louppe.tip."
    static let ids = ["small", "medium", "large"].map { prefix + $0 }
}

enum TipResult: Sendable { case completed, pending, cancelled }

@MainActor
protocol TipShop: AnyObject {
    func tips() async throws -> [Tip]
    func buy(_ id: String) async throws -> TipResult
    /// Tips that arrive by themselves, such as one a parent approved later.
    func listen(_ receive: @escaping @MainActor () -> Void)
    /// Whether this Apple Account has tipped before.
    func hasTipped() async -> Bool
}

@MainActor @Observable
final class Tips {
    enum Offer: Equatable { case loading, ready([Tip]), failed(String) }
    enum Purchase: Equatable { case none, running, pending, completed, failed(String) }

    private(set) var offer = Offer.loading
    private(set) var purchase = Purchase.none
    /// A tip was paid, now or before, here or on the Mac. Kept, so that the colors need not wait for Apple.
    private(set) var hasTipped = false
    @ObservationIgnored private let shop: any TipShop
    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored private let tipped: () -> Void
    @ObservationIgnored private var asking: Task<Void, Never>?
    @ObservationIgnored private var isLoading = false
    @ObservationIgnored private var loads = 0
    @ObservationIgnored private let patience: Duration

    private static let key = "has tipped"

    /// `tipped` is called for a new tip and for one from before. Without `defaults` nothing is read or saved.
    init(shop: any TipShop = AppleShop(), defaults: UserDefaults? = nil, patience: Duration = .seconds(20), tipped: @escaping () -> Void) {
        self.shop = shop
        self.defaults = defaults
        self.patience = patience
        self.tipped = tipped
    }

    /// Hears of tips from now on. The app does this once Home has everything.
    func begin() {
        guard asking == nil else { return }
        if defaults?.bool(forKey: Self.key) == true { hasTipped = true }
        shop.listen { [weak self] in self?.take(.completed) }
        ask()
    }

    private func ask() { asking = Task { if await shop.hasTipped() { remember() } } }

    private func remember() {
        if !hasTipped {
            hasTipped = true
            defaults?.set(true, forKey: Self.key)
        }
        tipped()
    }

    /// Returns once Apple has said whether he tipped before.
    func asked() async {
        begin()
        await asking?.value
    }

    /// The only time the app asks Apple for anything: when the tips are on the screen.
    func load() async {
        guard !isLoading else { return }
        // A tip on another device may have come since the start.
        if asking == nil { begin() } else if !hasTipped { ask() }
        isLoading = true
        // Without an answer he gets a way to ask again. One that comes later still counts.
        loads += 1
        let mine = loads
        let end = Task { [patience] in
            try await Task.sleep(for: patience)
            guard mine == loads else { return }
            isLoading = false
            if offer == .loading { offer = .failed(TipProblem.unavailable.localizedDescription) }
        }
        defer { end.cancel(); if mine == loads { isLoading = false } }
        if case .ready = offer {} else { offer = .loading }
        do {
            let found = try await shop.tips()
            let tips = Tip.ids.compactMap { id in found.first { $0.id == id } }
            offer = tips.isEmpty ? .failed(TipProblem.unavailable.localizedDescription) : .ready(tips)
        } catch { if mine == loads { offer = .failed(error.localizedDescription) } }
    }

    func buy(_ tip: Tip) async {
        guard purchase != .running, purchase != .pending else { return }
        // One that a parent approves later arrives through the listener.
        begin()
        purchase = .running
        do { take(try await shop.buy(tip.id)) } catch { purchase = .failed(error.localizedDescription) }
    }

    /// What came of a tip is read once. Apple never says that a parent declined, so a tip that waits must not
    /// block the next one. Approved later, it still arrives through `listen`.
    func closed() { if purchase != .running { purchase = .none } }

    private func take(_ result: TipResult) {
        switch result {
        case .completed: purchase = .completed; remember()
        case .pending: purchase = .pending
        case .cancelled: purchase = .none
        }
    }
}

enum TipProblem: LocalizedError {
    case unavailable, unverified

    var errorDescription: String? {
        switch self {
        case .unavailable: "Tips are unavailable right now. Try again later."
        case .unverified: "Apple could not verify the tip. Contact Alex if you were charged."
        }
    }
}

/// Tips through StoreKit. They unlock only the colors, so to verify, finish and remember one is all there is to deliver.
@MainActor
final class AppleShop: TipShop {
    private var products: [Product] = []
    private var listening: [Task<Void, Never>] = []

    deinit { for task in listening { task.cancel() } }

    func tips() async throws -> [Tip] {
        guard AppStore.canMakePayments else { throw TipProblem.unavailable }
        products = try await Product.products(for: Tip.ids).filter { $0.type == .consumable }
        return products.map { Tip(id: $0.id, name: $0.displayName, price: $0.displayPrice) }
    }

    func buy(_ id: String) async throws -> TipResult {
        guard AppStore.canMakePayments, let product = products.first(where: { $0.id == id }) else { throw TipProblem.unavailable }
        switch try await product.purchase() {
        case .success(let answer):
            guard await Self.finish(answer) else { throw TipProblem.unverified }
            return .completed
        case .pending: return .pending
        case .userCancelled: return .cancelled
        @unknown default: throw TipProblem.unavailable
        }
    }

    func listen(_ receive: @escaping @MainActor () -> Void) {
        guard listening.isEmpty else { return }
        listening = [
            Task { for await answer in Transaction.updates where await Self.finish(answer) { receive() } },
            Task { for await answer in Transaction.unfinished where await Self.finish(answer) { receive() } }
        ]
    }

    /// Finished tips are in here because Windows.plist sets SKIncludeConsumableInAppPurchaseHistory. StoreKit keeps this
    /// history up to date by itself, also after a reinstall, so there is nothing to restore by hand.
    nonisolated func hasTipped() async -> Bool {
        for await answer in Transaction.all where Self.tip(answer) != nil { return true }
        return false
    }

    private static func finish(_ answer: VerificationResult<Transaction>) async -> Bool {
        guard let tip = tip(answer) else { return false }
        await tip.finish()
        return true
    }

    private nonisolated static func tip(_ answer: VerificationResult<Transaction>) -> Transaction? {
        guard case .verified(let transaction) = answer, Tip.ids.contains(transaction.productID), transaction.revocationDate == nil else { return nil }
        return transaction
    }
}

#if DEBUG
/// Tips for tests of the screens, without Apple. `POCKET_TIPS` is `none` where nothing is for sale.
@MainActor
final class ScriptedShop: TipShop {
    private let isEmpty: Bool

    init?() {
        guard let script = ProcessInfo.processInfo.environment["POCKET_TIPS"] else { return nil }
        isEmpty = script == "none"
    }

    func tips() async throws -> [Tip] {
        isEmpty ? [] : zip(Tip.ids, [("Small Tip", "$2.99"), ("Medium Tip", "$4.99"), ("Large Tip", "$9.99")]).map { Tip(id: $0, name: $1.0, price: $1.1) }
    }
    func buy(_ id: String) async throws -> TipResult { .completed }
    func listen(_ receive: @escaping @MainActor () -> Void) {}
    func hasTipped() async -> Bool { false }
}
#endif
