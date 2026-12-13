import SwiftUI
import FirebaseFirestore

@MainActor @Observable
final class InboxModel {
    private(set) var chats: [Chat] = []
    private(set) var profiles: [String: Profile] = [:]
    private(set) var loaded = false
    private var listener: ListenerRegistration?

    func start(uid: String) {
        guard listener == nil else { return }
        listener = Firestore.firestore().collection("chats")
            .whereField("members", arrayContains: uid)
            .order(by: "lastMessageAt", descending: true).limit(to: 100)
            .addSnapshotListener { [weak self] snap, _ in
                guard let self else { return }
                self.chats = snap?.documents.compactMap { try? $0.data(as: Chat.self) } ?? []
                self.loaded = true
                for c in self.chats { self.loadProfile(c.peer(of: uid)) }
            }
    }

    var error: String?

    func hide(_ chat: Chat) async {
        guard let id = chat.id else { return }
        do { try await API.call("hideChat", ["chatId": id]) } catch { self.error = error.localizedDescription }
    }

    private func loadProfile(_ uid: String) {
        guard profiles[uid] == nil else { return }
        Firestore.firestore().document("profiles/\(uid)").getDocument { [weak self] snap, _ in
            if let p = try? snap?.data(as: Profile.self) { Task { @MainActor in self?.profiles[uid] = p } }
        }
    }
}

struct InboxView: View {
    @Environment(Session.self) private var session
    @Environment(Router.self) private var router
    @State private var model = InboxModel()
    @State private var filter = 0
    @State private var query = ""

    private var visible: [Chat] {
        let me = session.uid ?? ""
        return model.chats.filter { c in
            !c.isHidden(for: me) &&
            (filter == 0 || c.kind == "friend") &&
            (query.isEmpty || (model.profiles[c.peer(of: session.uid ?? "")]?.displayName.contains(query) ?? false))
        }
    }

    var body: some View {
        @Bindable var router = router
        NavigationStack(path: $router.inboxPath) {
            List {
                Picker("التصنيف", selection: $filter) { Text("الكل").tag(0); Text("الأصدقاء").tag(1) }
                    .pickerStyle(.segmented).listRowSeparator(.hidden).listRowBackground(Color.clear)
                ForEach(visible) { chat in
                    NavigationLink(value: chat.id ?? "") { ChatRow(chat: chat, me: session.uid ?? "", profile: model.profiles[chat.peer(of: session.uid ?? "")]) }
                        .listRowBackground(Palette.background)
                        .swipeActions {
                            Button(role: .destructive) { Task { await model.hide(chat) } } label: { Label("حذف", systemImage: "trash") }
                        }
                }
            }
            .listStyle(.plain)
            .overlay {
                if model.loaded && visible.isEmpty {
                    ContentUnavailableView {
                        Label("ماكو سوالف بعد", systemImage: "bubble.left.and.bubble.right")
                    } description: { Text("ابدأ سالفة جديدة وتطلع هنا") } actions: {
                        Button("ابدأ سالفة") { router.tab = .match }.buttonStyle(PrimaryButtonStyle()).frame(width: 200)
                    }
                }
            }
            .searchable(text: $query, prompt: "بحث")
            .navigationTitle("السوالف")
            .navigationDestination(for: String.self) { ChatView(chatId: $0) }
        }
        .toast($model.error)
        .onAppear { if let uid = session.uid { model.start(uid: uid) } }
    }
}

struct ChatRow: View {
    let chat: Chat
    let me: String
    let profile: Profile?
    var body: some View {
        let unread = chat.unread?[me] ?? 0
        HStack(spacing: 12) {
            MaskAvatar(seed: profile?.avatar ?? 0, size: 52, online: profile?.isOnline == true)
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(profile?.displayName ?? "مجهول").font(.app(.body, .semibold)).lineLimit(1)
                    if profile?.plus == true { Image(systemName: "crown.fill").font(.caption).foregroundStyle(Palette.accentText) }
                    if profile?.isBot == true { Text("بوت").font(.app(.caption2, .semibold)).foregroundStyle(Palette.secondary)
                        .padding(.horizontal, 6).padding(.vertical, 2).background(Palette.surface, in: Capsule()) }
                    Spacer()
                    if let at = chat.lastMessageAt?.dateValue() {
                        Text(at, format: .relative(presentation: .numeric, unitsStyle: .narrow))
                            .font(.app(.caption)).foregroundStyle(unread > 0 ? Palette.accentText : Palette.secondary)
                    }
                }
                HStack {
                    Text(preview).font(.app(.subheadline)).foregroundStyle(Palette.secondary).lineLimit(1)
                    Spacer()
                    if unread > 0 {
                        Text("\(unread)").font(.app(.caption, .bold)).foregroundStyle(Palette.onAccent)
                            .padding(.horizontal, 7).frame(minWidth: 22, minHeight: 22).background(Palette.orange, in: Capsule())
                    }
                }
            }
        }
        .padding(.vertical, 6)
    }
    private var preview: String {
        if !chat.isActive && chat.kind == "random" { return "انتهت السالفة" }
        guard let m = chat.lastMessage else { return "قول هلا 👋" }
        return (m.from == me ? "أنت: " : "") + m.preview
    }
}
