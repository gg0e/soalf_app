import SwiftUI
import UserNotifications

@MainActor @Observable
final class Router {
    static let shared = Router()
    enum Tab: Hashable { case match, inbox, friends, profile }
    var tab: Tab = .match
    var inboxPath: [String] = []   // chat ids

    func openChat(_ chatId: String) {
        tab = .inbox
        inboxPath = [chatId]
    }
}

struct RootView: View {
    @Environment(Session.self) private var session

    var body: some View {
        Group {
            switch session.phase {
            case .loading:
                SplashView()
            case .signedOut:
                WelcomeView()
            case .needsProfile:
                ProfileSetupView()
            case .suspended(let until):
                SuspendedView(until: until)
            case .ready:
                MainTabs()
            }
        }
        .animation(.smooth, value: phaseKey)
        .background(Palette.background.ignoresSafeArea())
    }

    private var phaseKey: Int {
        switch session.phase { case .loading: 0; case .signedOut: 1; case .needsProfile: 2; case .suspended: 3; case .ready: 4 }
    }
}

struct MainTabs: View {
    @Environment(Router.self) private var router
    @Environment(Session.self) private var session
    @State private var calls = IncomingCalls()

    var body: some View {
        @Bindable var router = router
        TabView(selection: $router.tab) {
            MatchView()
                .tabItem { Label("سالفة", systemImage: "bubble.left.and.bubble.right.fill") }
                .tag(Router.Tab.match)
            InboxView()
                .tabItem { Label("السوالف", systemImage: "tray.full.fill") }
                .tag(Router.Tab.inbox)
            FriendsView()
                .tabItem { Label("الأصدقاء", systemImage: "person.2.fill") }
                .tag(Router.Tab.friends)
            ProfileView()
                .tabItem { Label("حسابي", systemImage: "person.crop.circle.fill") }
                .tag(Router.Tab.profile)
        }
        .fullScreenCover(item: $calls.ring) { IncomingCallView(ring: $0) }
        .onAppear { if let uid = session.uid { calls.start(uid: uid) } }
        .task {
            let granted = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])) ?? false
            if granted { UIApplication.shared.registerForRemoteNotifications() }
        }
        .task {
            // Presence: a ping every 60s while the app is open.
            while !Task.isCancelled {
                try? await API.call("heartbeat")
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }
}

struct SplashView: View {
    var body: some View {
        LogoMark().frame(width: 96).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct SuspendedView: View {
    @Environment(Session.self) private var session
    let until: Date
    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "hand.raised.fill").font(.system(size: 48)).foregroundStyle(Palette.accentText)
            Text("حسابك موقوف مؤقتاً").font(.app(.title2, .bold))
            Text("وصلتنا بلاغات عن حسابك وراح يرجع يشتغل \(until.formatted(.relative(presentation: .named))). إذا تعتقد صار خطأ تواصل ويانا.")
                .font(.app(.body)).foregroundStyle(Palette.secondary).multilineTextAlignment(.center)
            Link("تواصل مع الدعم", destination: URL(string: "mailto:support@soalef.app")!)
                .buttonStyle(SecondaryButtonStyle())
            Button("تسجيل الخروج") { session.signOut() }.foregroundStyle(Palette.danger)
        }
        .padding(32)
    }
}
