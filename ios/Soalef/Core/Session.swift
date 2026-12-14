import Foundation
import AuthenticationServices
import CryptoKit
import FirebaseAuth
import FirebaseCore
import FirebaseFirestore
import GoogleSignIn
import FirebaseMessaging
import Observation

/// App-wide session: who is signed in, their public profile and their private (server-owned) data.
@MainActor @Observable
final class Session {
    enum Phase { case loading, signedOut, needsProfile, ready, suspended(Date) }

    private(set) var phase: Phase = .loading
    private(set) var uid: String?
    private(set) var profile: Profile?
    private(set) var priv = PrivateData()

    private let db = Firestore.firestore()
    private var listeners: [ListenerRegistration] = []
    private var authHandle: AuthStateDidChangeListenerHandle?
    private var currentNonce: String?

    init() {
        authHandle = Auth.auth().addStateDidChangeListener { [weak self] _, user in
            Task { @MainActor in self?.bind(user) }
        }
    }

    private func bind(_ user: User?) {
        listeners.forEach { $0.remove() }
        listeners.removeAll()
        uid = user?.uid
        profile = nil
        priv = PrivateData()
        guard let uid = user?.uid else { phase = .signedOut; return }
        phase = .loading
        listeners.append(db.document("private/\(uid)").addSnapshotListener { [weak self] snap, _ in
            guard let self else { return }
            self.priv = (try? snap?.data(as: PrivateData.self)) ?? PrivateData()
            self.updatePhase(docExists: snap?.exists == true)
        })
        listeners.append(db.document("profiles/\(uid)").addSnapshotListener { [weak self] snap, _ in
            self?.profile = try? snap?.data(as: Profile.self)
        })
    }

    private func updatePhase(docExists: Bool) {
        if priv.bannedForever == true { phase = .suspended(.distantFuture); return }
        if let until = priv.suspendedUntil?.dateValue(), until > .now { phase = .suspended(until); return }
        // The private doc is created by a server trigger a moment after sign-up. If it is slow,
        // continue to the profile form anyway: completing onboarding creates it too.
        if !docExists {
            phase = .loading
            let current = uid
            Task { [weak self] in
                #if PREVIEW
                try? await Task.sleep(for: .seconds(1))
                #else
                try? await Task.sleep(for: .seconds(6))
                #endif
                guard let self, self.uid == current, case .loading = self.phase else { return }
                self.phase = .needsProfile
            }
            return
        }
        phase = priv.onboarded ? .ready : .needsProfile
        if priv.onboarded { registerPushTokenOnce() }
    }

    /// The FCM token often arrives before sign-in; attach it to the account once we are signed in.
    private var pushRegisteredFor: String?
    private func registerPushTokenOnce() {
        guard let uid, pushRegisteredFor != uid else { return }
        pushRegisteredFor = uid
        Task {
            guard let token = try? await Messaging.messaging().token() else { pushRegisteredFor = nil; return }
            do { try await API.call("registerPushToken", ["token": token]) } catch { pushRegisteredFor = nil }
        }
        CallManager.shared.registerVoipToken()
    }

    // MARK: Sign in with Apple

    func prepareAppleRequest(_ request: ASAuthorizationAppleIDRequest) {
        let nonce = Self.randomNonce()
        currentNonce = nonce
        request.requestedScopes = []   // nothing personal is needed: the app is anonymous
        request.nonce = Self.sha256(nonce)
    }

    func completeApple(_ result: Result<ASAuthorization, Error>) async throws {
        guard case .success(let auth) = result,
              let cred = auth.credential as? ASAuthorizationAppleIDCredential,
              let tokenData = cred.identityToken, let token = String(data: tokenData, encoding: .utf8),
              let nonce = currentNonce else {
            if case .failure(let e) = result, (e as? ASAuthorizationError)?.code == .canceled { return }
            throw API.Failure(message: "فشل تسجيل الدخول عبر Apple")
        }
        let credential = OAuthProvider.appleCredential(withIDToken: token, rawNonce: nonce, fullName: nil)
        try await Auth.auth().signIn(with: credential)
    }

    // MARK: Google

    func signInWithGoogle() async throws {
        guard let clientID = FirebaseApp.app()?.options.clientID,
              let root = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first?.rootViewController
        else { throw API.Failure(message: "فشل تسجيل الدخول عبر Google") }
        GIDSignIn.sharedInstance.configuration = GIDConfiguration(clientID: clientID)
        let result = try await GIDSignIn.sharedInstance.signIn(withPresenting: root)
        guard let idToken = result.user.idToken?.tokenString else { throw API.Failure(message: "فشل تسجيل الدخول عبر Google") }
        let credential = GoogleAuthProvider.credential(withIDToken: idToken, accessToken: result.user.accessToken.tokenString)
        try await Auth.auth().signIn(with: credential)
    }

    /// Detaches this phone from the account first, so the next person to sign in here
    /// never receives this account's notifications.
    func signOut() {
        Task {
            var data: [String: Any] = ["token": (try? await Messaging.messaging().token()) ?? "none"]
            if let voip = CallManager.shared.voipToken { data["voip"] = voip }
            try? await API.call("unregisterPushToken", data)
            CallManager.shared.endAll()
            try? await Messaging.messaging().deleteToken()
            pushRegisteredFor = nil
            GIDSignIn.sharedInstance.signOut()
            try? Auth.auth().signOut()
        }
    }

    /// Account deletion. Accounts created with Apple must also revoke the Apple token
    /// (App Store requirement), which needs a fresh authorization from the user.
    func deleteAccount() async throws {
        if Auth.auth().currentUser?.providerData.contains(where: { $0.providerID == "apple.com" }) == true {
            let authorizer = AppleAuthorizer()
            let credential = try await authorizer.authorize()
            guard let codeData = credential.authorizationCode, let code = String(data: codeData, encoding: .utf8) else {
                throw API.Failure(message: "تعذّر التحقق من حساب Apple")
            }
            try await Auth.auth().revokeToken(withAuthorizationCode: code)
        }
        try await API.call("deleteAccount")
        try? await Messaging.messaging().deleteToken()
        pushRegisteredFor = nil
        GIDSignIn.sharedInstance.signOut()
        try? Auth.auth().signOut()
    }

    // MARK: Nonce helpers

    private static func randomNonce(length: Int = 32) -> String {
        // 64 symbols: every byte maps without bias.
        let chars = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz-_")
        var bytes = [UInt8](repeating: 0, count: length)
        _ = SecRandomCopyBytes(kSecRandomDefault, length, &bytes)
        return String(bytes.map { chars[Int($0) & 63] })
    }

    private static func sha256(_ s: String) -> String {
        SHA256.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

/// Runs a Sign in with Apple request outside the SwiftUI button (used to re-authorize before deletion).
@MainActor
final class AppleAuthorizer: NSObject, ASAuthorizationControllerDelegate, ASAuthorizationControllerPresentationContextProviding {
    private var continuation: CheckedContinuation<ASAuthorizationAppleIDCredential, Error>?

    func authorize() async throws -> ASAuthorizationAppleIDCredential {
        let request = ASAuthorizationAppleIDProvider().createRequest()
        request.requestedScopes = []
        let controller = ASAuthorizationController(authorizationRequests: [request])
        controller.delegate = self
        controller.presentationContextProvider = self
        return try await withCheckedThrowingContinuation { cont in
            continuation = cont
            controller.performRequests()
        }
    }

    nonisolated func authorizationController(controller: ASAuthorizationController, didCompleteWithAuthorization authorization: ASAuthorization) {
        MainActor.assumeIsolated {
            if let cred = authorization.credential as? ASAuthorizationAppleIDCredential { continuation?.resume(returning: cred) }
            else { continuation?.resume(throwing: API.Failure(message: "تعذّر التحقق من حساب Apple")) }
            continuation = nil
        }
    }

    nonisolated func authorizationController(controller: ASAuthorizationController, didCompleteWithError error: Error) {
        MainActor.assumeIsolated {
            let cancelled = (error as? ASAuthorizationError)?.code == .canceled
            continuation?.resume(throwing: API.Failure(message: cancelled ? "انلغى الحذف" : "تعذّر التحقق من حساب Apple"))
            continuation = nil
        }
    }

    nonisolated func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first ?? ASPresentationAnchor()
        }
    }
}
