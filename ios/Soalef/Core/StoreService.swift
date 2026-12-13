import Foundation
import StoreKit
import Observation

/// StoreKit 2 purchases. The app never grants anything itself: it hands Apple's signed
/// transaction to the server, which verifies it and credits the account. Only after the
/// server confirms is the transaction finished, so an interrupted purchase is retried.
@MainActor @Observable
final class StoreService {
    static let gemIDs = ["com.soalef.gems.100", "com.soalef.gems.550", "com.soalef.gems.1200", "com.soalef.gems.3000"]
    static let plusIDs = ["com.soalef.plus.monthly", "com.soalef.plus.yearly"]

    private(set) var gems: [Product] = []
    private(set) var plans: [Product] = []
    private(set) var busy = false
    var message: String?
    private var accountToken: UUID?
    private var updates: Task<Void, Never>?

    init() {
        updates = Task { [weak self] in
            for await result in Transaction.updates { await self?.handle(result) }
        }
    }

    func load() async {
        guard gems.isEmpty else { return }
        do {
            let products = try await Product.products(for: Self.gemIDs + Self.plusIDs)
            gems = products.filter { Self.gemIDs.contains($0.id) }.sorted { $0.price < $1.price }
            plans = products.filter { Self.plusIDs.contains($0.id) }.sorted { $0.price < $1.price }
        } catch { message = "تعذّر تحميل المتجر" }
    }

    private func token() async throws -> UUID {
        if let accountToken { return accountToken }
        let r = try await API.call("getPurchaseToken")
        guard let s = r["token"] as? String, let id = UUID(uuidString: s) else { throw API.Failure(message: "تعذّر تجهيز الشراء") }
        accountToken = id
        return id
    }

    func buy(_ product: Product) async {
        busy = true
        defer { busy = false }
        do {
            let result = try await product.purchase(options: [.appAccountToken(try await token())])
            switch result {
            case .success(let verification): await handle(verification, announce: true)
            case .pending: message = "عملية الشراء بانتظار الموافقة"
            case .userCancelled: break
            @unknown default: break
            }
        } catch { message = (error as? API.Failure)?.message ?? "ما تمت عملية الشراء" }
    }

    func restore() async {
        busy = true
        defer { busy = false }
        try? await AppStore.sync()
        for await result in Transaction.currentEntitlements { await handle(result) }
        message = "تم استرجاع المشتريات"
    }

    private func handle(_ result: VerificationResult<Transaction>, announce: Bool = false) async {
        // Local verification first; the server verifies the JWS signature again independently.
        guard case .verified(let transaction) = result else { return }
        do {
            try await API.call("verifyPurchase", ["signedTransaction": result.jwsRepresentation])
            await transaction.finish()
            if announce { message = Self.plusIDs.contains(transaction.productID) ? "أهلاً بك بـ Plus 👑" : "انضافت المجوهرات 💎" }
        } catch {
            // Not finished: StoreKit will deliver it again and we retry.
            if announce { message = (error as? API.Failure)?.message }
        }
    }
}
