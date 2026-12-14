import SwiftUI
import FirebaseCore
import FirebaseAppCheck
import FirebaseMessaging
import FirebaseAuth
import GoogleSignIn
import UserNotifications

final class AppCheckFactory: NSObject, AppCheckProviderFactory {
    func createProvider(with app: FirebaseApp) -> AppCheckProvider? {
        #if DEBUG
        return AppCheckDebugProvider(app: app)
        #else
        // App Attest proves requests come from the genuine, unmodified app on a real device.
        return AppAttestProvider(app: app)
        #endif
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate, MessagingDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        // Firebase is configured in SoalefApp.init(), which runs before this method.
        Messaging.messaging().delegate = self
        UNUserNotificationCenter.current().delegate = self
        // PushKit must be ready at launch so a VoIP push can wake the app and ring through CallKit.
        MainActor.assumeIsolated { CallManager.shared.startPushKit() }
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        Messaging.messaging().apnsToken = deviceToken
    }

    func messaging(_ messaging: Messaging, didReceiveRegistrationToken fcmToken: String?) {
        // Only attach the token to a signed-in account; Session also registers it after sign-in.
        guard let fcmToken, Auth.auth().currentUser != nil else { return }
        Task { try? await API.call("registerPushToken", ["token": fcmToken]) }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        // No banner for the chat that is already on screen.
        let chatId = notification.request.content.userInfo["chatId"] as? String
        let active = await MainActor.run { Router.shared.activeChatId }
        if let chatId, chatId == active { return [] }
        // Incoming calls ring through CallKit.
        if notification.request.content.userInfo["callId"] != nil { return [] }
        return [.banner, .sound, .list]
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        if let chatId = response.notification.request.content.userInfo["chatId"] as? String {
            await MainActor.run { Router.shared.openChat(chatId) }
        }
    }
}

@main
struct SoalefApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var session: Session
    @State private var store: StoreService

    init() {
        // SwiftUI builds the App (and its Session) before the app delegate's didFinishLaunching,
        // so Firebase must be configured here, before anything touches Auth or Firestore.
        if FirebaseApp.app() == nil {
            AppCheck.setAppCheckProviderFactory(AppCheckFactory())
            FirebaseApp.configure()
            #if PREVIEW
            Demo.start()   // preview build: no server, everything stays on the phone
            #endif
        }
        _session = State(initialValue: Session())
        _store = State(initialValue: StoreService())
    }
    @AppStorage("appearance") private var appearance: AppearanceMode = .system

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(session)
                .environment(store)
                .environment(Router.shared)
                .environment(\.layoutDirection, .rightToLeft)
                .environment(\.locale, Locale(identifier: "ar"))
                .preferredColorScheme(appearance.colorScheme)
                .tint(Palette.orange)
                .onOpenURL { GIDSignIn.sharedInstance.handle($0) }
        }
    }
}
