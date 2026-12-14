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
        #if PREVIEW
        return try await Demo.handle(name, data)
        #else
        do {
            let result = try await functions.httpsCallable(name).call(data)
            return result.data as? [String: Any] ?? [:]
        } catch let error as NSError where error.domain == FunctionsErrorDomain {
            throw Failure(message: message(for: error))
        } catch {
            throw Failure(message: "تأكد من الإنترنت وجرّب مرة ثانية")
        }
        #endif
    }

    /// Our server writes its own messages in Arabic; system errors (English codes) get a friendly Arabic text.
    private static func message(for error: NSError) -> String {
        let text = error.localizedDescription
        if text.range(of: "\\p{Arabic}", options: .regularExpression) != nil { return text }
        switch FunctionsErrorCode(rawValue: error.code) {
        case .unavailable, .deadlineExceeded: return "الخدمة مو متوفرة هسه، جرّب بعد شوية"
        case .unauthenticated: return "سجّل دخولك مرة ثانية"
        case .permissionDenied: return "ما عندك صلاحية لهالشي"
        case .resourceExhausted: return "هواية طلبات، استنى شوية وجرّب"
        case .notFound, .unimplemented: return "الخدمة بعدها مو جاهزة، جرّب بعد شوية"
        default: return "صار خطأ، جرّب مرة ثانية"
        }
    }
}
