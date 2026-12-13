import AVFoundation
import SwiftUI
import FirebaseFirestore

@MainActor @Observable
final class FriendsModel {
    private(set) var friends: [Friend] = []
    private(set) var requests: [FriendRequest] = []
    private(set) var profiles: [String: Profile] = [:]
    var error: String?
    private var listeners: [ListenerRegistration] = []
    /// One live profile listener per person shown, removed when they leave the list.
    private var profileListeners: [String: ListenerRegistration] = [:]

    func start(uid: String) {
        guard listeners.isEmpty else { return }
        let db = Firestore.firestore()
        listeners.append(db.collection("friends/\(uid)/list").addSnapshotListener { [weak self] snap, _ in
            guard let self else { return }
            self.friends = snap?.documents.compactMap { try? $0.data(as: Friend.self) } ?? []
            self.syncProfiles()
        })
        listeners.append(db.collection("friendRequests").whereField("to", isEqualTo: uid).addSnapshotListener { [weak self] snap, _ in
            guard let self else { return }
            self.requests = snap?.documents.compactMap { try? $0.data(as: FriendRequest.self) } ?? []
            self.syncProfiles()
        })
    }

    private func syncProfiles() {
        let wanted = Set(friends.compactMap(\.id) + requests.map(\.from))
        for (uid, l) in profileListeners where !wanted.contains(uid) { l.remove(); profileListeners[uid] = nil }
        for uid in wanted where profileListeners[uid] == nil {
            profileListeners[uid] = Firestore.firestore().document("profiles/\(uid)").addSnapshotListener { [weak self] snap, _ in
                if let p = try? snap?.data(as: Profile.self) { self?.profiles[uid] = p }
            }
        }
    }

    func respond(_ r: FriendRequest, accept: Bool) async {
        do { try await API.call("respondFriendRequest", ["from": r.from, "accept": accept]) }
        catch { self.error = error.localizedDescription }
    }

    func remove(_ uid: String) async {
        do { try await API.call("removeFriend", ["uid": uid]) } catch { self.error = error.localizedDescription }
    }
}

struct FriendsView: View {
    @Environment(Session.self) private var session
    @Environment(Router.self) private var router
    @State private var model = FriendsModel()

    var body: some View {
        NavigationStack {
            List {
                if !model.requests.isEmpty {
                    Section("طلبات الصداقة") {
                        ForEach(model.requests) { r in
                            HStack(spacing: 12) {
                                MaskAvatar(seed: model.profiles[r.from]?.avatar ?? 0, size: 44)
                                Text(model.profiles[r.from]?.displayName ?? "…").font(.app(.body, .semibold))
                                Spacer()
                                Button { Task { await model.respond(r, accept: false) } } label: { Image(systemName: "xmark") }
                                    .buttonStyle(.bordered).accessibilityLabel("رفض")
                                Button { Task { await model.respond(r, accept: true) } } label: { Image(systemName: "checkmark") }
                                    .buttonStyle(.borderedProminent).accessibilityLabel("قبول")
                            }
                        }
                    }
                }
                Section(model.friends.isEmpty ? "" : "أصدقائي") {
                    ForEach(model.friends) { f in
                        let p = model.profiles[f.id ?? ""]
                        HStack(spacing: 12) {
                            MaskAvatar(seed: p?.avatar ?? 0, size: 48, online: p?.isOnline == true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(p?.displayName ?? "…").font(.app(.body, .semibold))
                                Text(p?.isOnline == true ? "متصل الآن" : (p.map { "\(Countries.flag($0.country)) \($0.countryName)" } ?? ""))
                                    .font(.app(.caption)).foregroundStyle(p?.isOnline == true ? Palette.success : Palette.secondary)
                            }
                            Spacer()
                            Button { CallManager.shared.startCall(peer: f.id ?? "", name: p?.displayName ?? "صديق") } label: { Image(systemName: "phone.fill") }
                                .buttonStyle(.borderless).accessibilityLabel("اتصال")
                            Button { router.openChat(f.chatId) } label: { Image(systemName: "bubble.left.fill") }
                                .buttonStyle(.borderless).accessibilityLabel("محادثة")
                        }
                        .swipeActions {
                            Button(role: .destructive) { Task { await model.remove(f.id ?? "") } } label: { Label("حذف", systemImage: "person.badge.minus") }
                        }
                    }
                }
            }
            .overlay {
                if model.friends.isEmpty && model.requests.isEmpty {
                    ContentUnavailableView("ماكو أصدقاء بعد", systemImage: "person.2",
                                           description: Text("إذا عجبتك سالفة، اضغط إضافة صديق وتگدرون تكملون وتتصلون."))
                }
            }
            .navigationTitle("الأصدقاء")
        }
        .toast($model.error)
        .onAppear { if let uid = session.uid { model.start(uid: uid) } }
        .task(id: model.friends.isEmpty) {
            // Calls can be answered from the lock screen, where iOS cannot ask for the microphone.
            if !model.friends.isEmpty, AVAudioApplication.shared.recordPermission == .undetermined {
                _ = await AVAudioApplication.requestRecordPermission()
            }
        }
    }
}

