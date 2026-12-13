import SwiftUI
import FirebaseFirestore

@MainActor @Observable
final class MatchModel {
    enum State: Equatable { case idle, searching, matched(String) }
    var state: State = .idle
    var error: String?
    var onlineCount: Int?
    private var signal: ListenerRegistration?
    private var stats: ListenerRegistration?
    private var searchTask: Task<Void, Never>?
    private var searchStarted = Date.distantPast

    func listen(uid: String) {
        guard signal == nil else { return }
        signal = Firestore.firestore().document("matchSignals/\(uid)").addSnapshotListener { [weak self] snap, _ in
            guard let self, self.state == .searching, let data = snap?.data() else { return }
            // Ignore signals left over from an earlier search.
            let at = (data["at"] as? Timestamp)?.dateValue() ?? .distantPast
            guard at > self.searchStarted.addingTimeInterval(-2) else { return }
            if let chatId = data["chatId"] as? String {
                self.found(chatId)
            } else if data["reason"] as? String == "gems" {
                self.stopSearch()
                self.error = "خلص رصيد المجوهرات للفلتر"
            }
        }
        stats = Firestore.firestore().document("stats/online").addSnapshotListener { [weak self] snap, _ in
            self?.onlineCount = snap?.data()?["count"] as? Int
        }
    }

    /// Polls the server while searching: keeps our queue entry fresh and retries pairing.
    func start(gender: String, country: String) {
        guard state != .searching else { return }
        state = .searching
        searchStarted = .now
        searchTask?.cancel()
        searchTask = Task {
            var poll = false
            while !Task.isCancelled, state == .searching {
                do {
                    let r = try await API.call("findMatch", ["gender": gender, "country": country, "poll": poll])
                    poll = true
                    if r["status"] as? String == "matched", let id = r["chatId"] as? String { found(id); return }
                } catch {
                    if !Task.isCancelled { stopSearch(); self.error = error.localizedDescription }
                    return
                }
                if Date.now.timeIntervalSince(searchStarted) > 120 {
                    cancel(); error = "ما لقينا أحد هالمرة، جرّب مرة ثانية"; return
                }
                try? await Task.sleep(for: .seconds(6))
            }
        }
    }

    private func found(_ chatId: String) {
        guard state == .searching else { return }
        searchTask?.cancel()
        state = .matched(chatId)
    }

    private func stopSearch() {
        searchTask?.cancel()
        state = .idle
    }

    func cancel() {
        guard state == .searching else { return }
        stopSearch()
        Task { try? await API.call("cancelMatch") }
    }
}

struct MatchView: View {
    @Environment(Session.self) private var session
    @Environment(Router.self) private var router
    @State private var model = MatchModel()
    @State private var gender = "any"
    @State private var country = "any"
    @State private var showStore = false
    @State private var showCountry = false
    @Environment(\.scenePhase) private var scenePhase

    private var filtered: Bool { gender != "any" || country != "any" }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let n = model.onlineCount {
                    HStack(spacing: 6) {
                        Circle().fill(Palette.success).frame(width: 8, height: 8)
                        Text("\(n.formatted()) شخص متصل الآن")
                    }
                    .font(.app(.subheadline)).foregroundStyle(Palette.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, Metrics.pad)
                }

                Spacer()
                SearchOrb(active: model.state == .searching).frame(width: 260, height: 260)
                Spacer()

                VStack(spacing: 12) {
                    SectionCard {
                        HStack {
                            Text("أسولف مع").font(.app(.body))
                            Spacer()
                            Picker("أسولف مع", selection: $gender) {
                                Text("الكل").tag("any"); Text("شباب").tag("male"); Text("بنات").tag("female")
                            }
                            .pickerStyle(.segmented).fixedSize()
                        }
                        .padding(.horizontal, 16).frame(minHeight: 54)
                        Divider().padding(.leading, 16)
                        Button { showCountry = true } label: {
                            HStack {
                                Text("الدولة").font(.app(.body)).foregroundStyle(Palette.text)
                                Spacer()
                                Text(country == "any" ? "كل العالم" : "\(Countries.flag(country)) \(Countries.name(country))")
                                    .foregroundStyle(Palette.secondary)
                                Image(systemName: "chevron.left").font(.caption.bold()).foregroundStyle(Palette.tertiary)
                            }
                            .padding(.horizontal, 16).frame(minHeight: 54)
                        }
                    }
                    .disabled(model.state == .searching)

                    if filtered {
                        Text(session.priv.isPlus ? "الفلاتر مجانية لأنك مشترك Plus" : "الفلتر ينخصم منه ٥ مجوهرات بس إذا لقينا أحد")
                            .font(.app(.footnote)).foregroundStyle(Palette.secondary)
                    }

                    if model.state == .searching {
                        Button("إلغاء البحث") { model.cancel() }.buttonStyle(SecondaryButtonStyle())
                    } else {
                        Button("ابدأ سالفة") { startSearch() }
                            .buttonStyle(PrimaryButtonStyle())
                    }
                }
                .padding(.horizontal, Metrics.pad).padding(.bottom, 12)
            }
            .background(Palette.background)
            .navigationTitle("ابدأ سالفة")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { showStore = true } label: { GemBadge(count: session.priv.gems) }
                }
            }
            .navigationDestination(isPresented: Binding(
                get: { if case .matched = model.state { true } else { false } },
                set: { if !$0 { model.state = .idle } })) {
                if case .matched(let id) = model.state {
                    ChatView(chatId: id, onNext: { startSearch() })
                }
            }
            .sheet(isPresented: $showStore) { StoreView() }
            .sheet(isPresented: $showCountry) { CountryPicker(selection: $country, allowAny: true) }
        }
        .toast($model.error)
        .onAppear { if let uid = session.uid { model.listen(uid: uid) } }
        .onChange(of: router.newMatchRequest) { _, _ in
            if case .matched = model.state { model.state = .idle }
            Task { try? await Task.sleep(for: .milliseconds(400)); startSearch() }
        }
        // Leaving the app stops the search, so nobody is matched with an empty phone.
        .onChange(of: scenePhase) { _, phase in if phase == .background { model.cancel() } }
        .sensoryFeedback(.success, trigger: model.state) { _, new in if case .matched = new { true } else { false } }
    }
}

extension MatchView {
    private func startSearch() {
        if filtered && !session.priv.isPlus && session.priv.gems < 5 { showStore = true; return }
        model.start(gender: gender, country: country)
    }
}

/// Concentric rings with drifting masks; pulses while searching.
struct SearchOrb: View {
    let active: Bool
    @State private var pulse = false
    var body: some View {
        ZStack {
            ForEach(0..<3) { i in
                Circle().stroke(Palette.separator, lineWidth: 1)
                    .scaleEffect(active && pulse ? 1.0 + CGFloat(i) * 0.04 : 1.0 - CGFloat(2 - i) * 0.26)
                    .opacity(active ? (pulse ? 0.3 : 1) : 1)
            }
            Circle().fill(Palette.surface).frame(width: 130, height: 130)
            MaskAvatar(seed: 0, size: 34).offset(x: -90, y: -96).opacity(active ? 1 : 0.9)
            MaskAvatar(seed: 1, size: 28).offset(x: 100, y: 80)
            MaskAvatar(seed: 3, size: 22).offset(x: 122, y: -20)
            ZStack {
                Circle().fill(Palette.orange).frame(width: 108, height: 108)
                    .shadow(color: Palette.orange.opacity(0.35), radius: active ? 24 : 12, y: 10)
                LogoMark(stroke: Palette.onAccent, mask: Palette.onAccent).frame(width: 64)
            }
            .scaleEffect(active && pulse ? 1.06 : 1)
        }
        .animation(active ? .easeInOut(duration: 1.1).repeatForever(autoreverses: true) : .smooth, value: pulse)
        .onChange(of: active, initial: true) { _, on in pulse = on }
        .accessibilityLabel(active ? "جاري البحث عن شخص" : "")
    }
}

struct CountryPicker: View {
    @Binding var selection: String
    var allowAny = false
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    var body: some View {
        NavigationStack {
            List {
                if allowAny && query.isEmpty {
                    row("any", title: "كل العالم", flag: "🌍")
                }
                ForEach(Countries.sorted.filter { query.isEmpty || Countries.name($0).contains(query) }, id: \.self) {
                    row($0, title: Countries.name($0), flag: Countries.flag($0))
                }
            }
            .searchable(text: $query, prompt: "ابحث عن دولة")
            .navigationTitle("اختار الدولة").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("إغلاق") { dismiss() } } }
        }
    }
    private func row(_ code: String, title: String, flag: String) -> some View {
        Button { selection = code; dismiss() } label: {
            HStack {
                Text("\(flag)  \(title)").foregroundStyle(Palette.text)
                Spacer()
                if selection == code { Image(systemName: "checkmark").foregroundStyle(Palette.accentText) }
            }
        }
    }
}
