import Foundation
import AuthenticationServices
import CryptoKit
import FirebaseAuth
import FirebaseCore
import FirebaseFirestore
import GoogleSignIn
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
        if let until = priv.suspendedUntil?.dateValue(), until > .now { phase = .suspended(until); return }
        // The private doc is created by a server trigger a moment after sign-up.
        if !docExists { phase = .loading; return }
        phase = priv.onboarded ? .ready : .needsProfile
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

    func signOut() {
        GIDSignIn.sharedInstance.signOut()
        try? Auth.auth().signOut()
    }

    func deleteAccount() async throws {
        try await API.call("deleteAccount")
        signOut()
    }

    // MARK: Nonce helpers

    private static func randomNonce(length: Int = 32) -> String {
        let chars = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVXYZabcdefghijklmnopqrstuvwxyz-._")
        var bytes = [UInt8](repeating: 0, count: length)
        _ = SecRandomCopyBytes(kSecRandomDefault, length, &bytes)
        return String(bytes.map { chars[Int($0) % chars.count] })
    }

    private static func sha256(_ s: String) -> String {
        SHA256.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
