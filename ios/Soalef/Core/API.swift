import Foundation
import FirebaseFunctions

/// Thin wrapper over the Cloud Functions callables. Every sensitive action goes through here,
/// so the server, not the app, decides balances, matches and permissions.
enum API {
    private static let functions = Functions.functions(region: "europe-west1")

    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    @discardableResult
    static func call(_ name: String, _ data: [String: Any] = [:]) async throws -> [String: Any] {
        do {
            let result = try await functions.httpsCallable(name).call(data)
            return result.data as? [String: Any] ?? [:]
        } catch let error as NSError where error.domain == FunctionsErrorDomain {
            throw Failure(message: error.localizedDescription.isEmpty ? "صار خطأ، جرّب مرة ثانية" : error.localizedDescription)
        } catch {
            throw Failure(message: "تأكد من الإنترنت وجرّب مرة ثانية")
        }
    }
}
