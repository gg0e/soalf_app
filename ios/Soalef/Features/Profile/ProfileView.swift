import SwiftUI
import FirebaseFirestore

struct ProfileView: View {
    @Environment(Session.self) private var session
    @AppStorage("appearance") private var appearance: AppearanceMode = .system
    @State private var showStore = false
    @State private var showEdit = false
    @State private var confirmDelete = false
    @State private var confirmSignOut = false
    @State private var deleting = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 14) {
                        MaskAvatar(seed: session.profile?.avatar ?? 0, size: 64)
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text(session.profile?.displayName ?? "").font(.app(.title3, .bold))
                                if session.priv.isPlus { Image(systemName: "crown.fill").foregroundStyle(Palette.accentText) }
                            }
                            if let p = session.profile {
                                Text("\(Countries.flag(p.country)) \(p.countryName)\(p.age.map { " · \($0) سنة" } ?? "")")
                                    .font(.app(.subheadline)).foregroundStyle(Palette.secondary)
                            }
                        }
                        Spacer()
                        Button("تعديل") { showEdit = true }.buttonStyle(.bordered)
                    }
                    .padding(.vertical, 6)
                }

                Section {
                    Button { showStore = true } label: {
                        HStack {
                            Label("المجوهرات", systemImage: "diamond.fill")
                            Spacer()
                            Text(session.priv.gems, format: .number).foregroundStyle(Palette.secondary)
                        }
                    }
                    Button { showStore = true } label: {
                        HStack {
                            Label("سوالف Plus", systemImage: "crown.fill")
                            Spacer()
                            Text(session.priv.isPlus ? "مفعّل" : "اشترك").foregroundStyle(Palette.accentText)
                        }
                    }
                }
                .foregroundStyle(Palette.text)

                Section("المظهر") {
                    Picker("الوضع", selection: $appearance) {
                        ForEach(AppearanceMode.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                }

                Section("المساعدة والأمان") {
                    NavigationLink { BlockedUsersView() } label: { Label("المحظورين", systemImage: "hand.raised.slash") }
                    Link(destination: Links.guidelines) { Label("إرشادات المجتمع", systemImage: "shield.lefthalf.filled") }
                    Link(destination: Links.support) { Label("تواصل مع الدعم", systemImage: "envelope") }
                    Link(destination: Links.terms) { Label("شروط الاستخدام", systemImage: "doc.text") }
                    Link(destination: Links.privacy) { Label("سياسة الخصوصية", systemImage: "hand.raised") }
                    Button { if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) } } label: {
                        Label("الإشعارات والأذونات", systemImage: "bell.badge")
                    }
                }
                .foregroundStyle(Palette.text)

                Section {
                    Button("تسجيل الخروج") { confirmSignOut = true }.foregroundStyle(Palette.text)
                    Button("حذف الحساب نهائياً", role: .destructive) { confirmDelete = true }
                } footer: {
                    Text("الحذف يمسح ملفك، رصيدك، أصدقاءك ووسائطك نهائياً. الاشتراك يتلغى من إعدادات Apple.")
                }
            }
            .navigationTitle("حسابي")
            .sheet(isPresented: $showStore) { StoreView() }
            .sheet(isPresented: $showEdit) { EditProfileView() }
            .confirmationDialog("تسجيل الخروج؟", isPresented: $confirmSignOut, titleVisibility: .visible) {
                Button("خروج", role: .destructive) { session.signOut() }
            }
            .alert("تحذف حسابك نهائياً؟", isPresented: $confirmDelete) {
                Button("حذف", role: .destructive) {
                    deleting = true
                    Task {
                        do { try await session.deleteAccount() } catch { self.error = error.localizedDescription }
                        deleting = false
                    }
                }
                Button("إلغاء", role: .cancel) {}
            } message: {
                Text("ما تگدر ترجعه، والمجوهرات المتبقية راح تضيع. إذا دخلت بـ Apple راح نطلب تأكيد هويتك مرة ثانية.")
            }
            .overlay { if deleting { ProgressView().controlSize(.large) } }
        }
        .toast($error)
    }
}

struct EditProfileView: View {
    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var country = "IQ"
    @State private var avatar = 0
    @State private var busy = false
    @State private var error: String?
    @State private var pickCountry = false

    var body: some View {
        NavigationStack {
            Form {
                Section("الصورة") {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 12) {
                            ForEach(0..<MaskAvatar.tones.count, id: \.self) { i in
                                Button { avatar = i } label: {
                                    MaskAvatar(seed: i, size: 56)
                                        .overlay(Circle().stroke(Palette.orange, lineWidth: avatar == i ? 3 : 0).padding(-4))
                                }
                                .accessibilityLabel("صورة \(i + 1)")
                            }
                        }
                        .padding(.vertical, 8).padding(.horizontal, 4)
                    }
                }
                Section {
                    TextField("اسم العرض", text: $name)
                } header: { Text("الاسم") } footer: { Text(NameRules.issue(name) ?? "تگدر تغيّر اسمك مرة كل ٧ أيام.") }
                Section {
                    Button { pickCountry = true } label: {
                        HStack { Text("الدولة").foregroundStyle(Palette.text); Spacer(); Text("\(Countries.flag(country)) \(Countries.name(country))").foregroundStyle(Palette.secondary) }
                    }
                }
            }
            .navigationTitle("تعديل الملف").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("إلغاء") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("حفظ") { save() }.disabled(busy || NameRules.issue(name) != nil) }
            }
            .sheet(isPresented: $pickCountry) { CountryPicker(selection: $country) }
            .onAppear {
                name = session.profile?.displayName ?? ""
                country = session.profile?.country ?? "IQ"
                avatar = session.profile?.avatar ?? 0
            }
        }
        .toast($error)
    }

    private func save() {
        guard let p = session.profile else { return }
        var data: [String: Any] = [:]
        if name != p.displayName { data["displayName"] = name }
        if country != p.country { data["country"] = country }
        if avatar != p.avatar { data["avatar"] = avatar }
        guard !data.isEmpty else { dismiss(); return }
        busy = true
        Task {
            do { try await API.call("updateProfile", data); dismiss() } catch { self.error = error.localizedDescription }
            busy = false
        }
    }
}

struct BlockedUsersView: View {
    @Environment(Session.self) private var session
    @State private var blocked: [BlockedUser] = []
    @State private var listener: ListenerRegistration?
    @State private var error: String?

    var body: some View {
        List {
            ForEach(blocked) { b in
                HStack {
                    MaskAvatar(seed: (b.id ?? "").unicodeScalars.reduce(0) { $0 + Int($1.value) }, size: 40)
                    Text(b.name ?? "مستخدم").font(.app(.body))
                    Spacer()
                    Button("إلغاء الحظر") {
                        Task {
                            do { try await API.call("unblockUser", ["uid": b.id ?? ""]) }
                            catch { self.error = error.localizedDescription }
                        }
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
        .overlay {
            if blocked.isEmpty {
                ContentUnavailableView("ماكو محظورين", systemImage: "hand.raised.slash", description: Text("الأشخاص اللي تحظرهم يطلعون هنا."))
            }
        }
        .navigationTitle("المحظورين")
        .toast($error)
        .onAppear {
            guard listener == nil, let uid = session.uid else { return }
            listener = Firestore.firestore().collection("private/\(uid)/blocks").order(by: "at", descending: true)
                .addSnapshotListener { snap, _ in blocked = snap?.documents.compactMap { try? $0.data(as: BlockedUser.self) } ?? [] }
        }
        .onDisappear { listener?.remove(); listener = nil }
    }
}
