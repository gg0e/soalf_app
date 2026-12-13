import SwiftUI
import PhotosUI

struct ChatView: View {
    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss
    @State private var model: ChatModel?
    let chatId: String

    var body: some View {
        Group {
            if let model { ChatScreen(model: model, onLeave: { dismiss() }) } else { ProgressView() }
        }
        .onAppear {
            if model == nil, let uid = session.uid { model = ChatModel(chatId: chatId, me: uid) }
            model?.start()
        }
        .onDisappear { model?.stop() }
        .toolbar(.hidden, for: .tabBar)
    }
}

private struct ChatScreen: View {
    @Bindable var model: ChatModel
    let onLeave: () -> Void
    @State private var draft = ""
    @State private var showReport = false
    @State private var confirmSkip = false
    @State private var confirmBlock = false
    @State private var photoItem: PhotosPickerItem?
    @State private var sendSecret = false
    @State private var showPicker = false
    @State private var recorder = VoiceRecorder()
    @FocusState private var focused: Bool

    private let starters = ["شنو هوايتك؟", "آخر فلم شفته؟", "چاي لو قهوة؟", "شنو أحلى أكلة عندك؟", "سافرت لمكان حلو؟"]

    var body: some View {
        VStack(spacing: 0) {
            messagesList
            if model.chat?.isActive == false {
                endedBanner
            } else {
                if model.messages.count < 3 { startersRow }
                composer
            }
        }
        .background(Palette.background)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { header }
        .sheet(isPresented: $showReport) { ReportSheet { reason, note in Task { await model.report(reason, note: note); onLeave() } } }
        .confirmationDialog("تنهي السالفة؟", isPresented: $confirmSkip, titleVisibility: .visible) {
            Button("إنهاء والبحث عن غيره", role: .destructive) { Task { await model.skip(); onLeave() } }
        }
        .confirmationDialog("تحظر هذا الشخص؟ ما راح يگدر يكلمك أو يطلعلك بعد.", isPresented: $confirmBlock, titleVisibility: .visible) {
            Button("حظر", role: .destructive) { Task { await model.block(); onLeave() } }
        }
        .photosPicker(isPresented: $showPicker, selection: $photoItem, matching: .images)
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self), let img = UIImage(data: data) {
                    await model.sendImage(img, secret: sendSecret)
                }
                photoItem = nil
            }
        }
        .toast($model.error)
        .toast($model.notice)
    }

    @ToolbarContentBuilder private var header: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            HStack(spacing: 10) {
                MaskAvatar(seed: model.peer?.avatar ?? 0, size: 34, online: model.peer?.isOnline == true)
                VStack(alignment: .leading, spacing: 0) {
                    Text(model.peer?.displayName ?? "…").font(.app(.subheadline, .semibold))
                    if let p = model.peer {
                        Text("\(Countries.flag(p.country)) \(p.countryName)\(p.age.map { " · \($0)" } ?? "")")
                            .font(.app(.caption)).foregroundStyle(Palette.secondary)
                    }
                }
            }
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            if !model.isFriend && model.chat?.kind == "random" {
                Button { Task { await model.addFriend() } } label: { Image(systemName: model.requestSent ? "person.badge.clock" : "person.badge.plus") }
                    .disabled(model.requestSent).accessibilityLabel("إضافة صديق")
            }
            Menu {
                if model.chat?.kind == "random" && model.chat?.isActive == true {
                    Button { confirmSkip = true } label: { Label("سالفة جديدة", systemImage: "forward.fill") }
                }
                Button { showReport = true } label: { Label("إبلاغ", systemImage: "exclamationmark.bubble") }
                Button(role: .destructive) { confirmBlock = true } label: { Label("حظر", systemImage: "hand.raised") }
            } label: { Image(systemName: "ellipsis.circle") }
                .accessibilityLabel("خيارات")
        }
    }

    private var messagesList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 4) {
                    Text("بدأت السالفة. احترم الطرف الثاني، وبلّغ عن أي إساءة.")
                        .font(.app(.caption)).foregroundStyle(Palette.secondary)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(Palette.surface, in: Capsule()).padding(.vertical, 12)
                    ForEach(model.messages) { m in
                        MessageRow(message: m, mine: m.from == model.me, model: model).id(m.id)
                    }
                    if model.uploading {
                        HStack { Spacer(); ProgressView().padding(12) }
                    }
                }
                .padding(.horizontal, 12).padding(.bottom, 8)
            }
            .scrollDismissesKeyboard(.interactively)
            .defaultScrollAnchor(.bottom)
            .onChange(of: model.messages.count) { _, _ in
                withAnimation(.snappy) { proxy.scrollTo(model.messages.last?.id, anchor: .bottom) }
            }
        }
    }

    private var startersRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(starters, id: \.self) { s in
                    Button(s) { model.send(text: s) }
                        .font(.app(.subheadline)).foregroundStyle(Palette.text)
                        .padding(.horizontal, 14).frame(height: 36)
                        .background(Palette.surface, in: Capsule())
                }
            }
            .padding(.horizontal, 12)
        }
        .padding(.vertical, 6)
    }

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 8) {
            Menu {
                Button { sendSecret = false; showPicker = true } label: { Label("صورة", systemImage: "photo") }
                Button { sendSecret = true; showPicker = true } label: { Label("صورة سرية (تنشاف مرة وحدة)", systemImage: "eye.slash") }
            } label: {
                Image(systemName: "plus").font(.system(size: 20, weight: .semibold)).foregroundStyle(Palette.text)
                    .frame(width: 40, height: 40)
            }
            .accessibilityLabel("إرفاق")

            if recorder.isRecording {
                HStack {
                    Circle().fill(Palette.danger).frame(width: 8, height: 8)
                    Text(Duration.seconds(recorder.elapsed).formatted(.time(pattern: .minuteSecond))).monospacedDigit()
                    Spacer()
                    Button("إلغاء") { recorder.cancel() }.foregroundStyle(Palette.danger)
                }
                .font(.app(.body)).padding(.horizontal, 14).frame(height: 40)
                .background(Palette.surface, in: Capsule())
            } else {
                TextField("اكتب رسالة", text: $draft, axis: .vertical)
                    .lineLimit(1...5).focused($focused)
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .background(Palette.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            }

            if draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Button {
                    if recorder.isRecording {
                        if let clip = recorder.stop() {
                            Task { await model.send(media: clip.data, type: "voice", contentType: "audio/m4a", ext: "m4a", secret: false, durationMs: clip.durationMs) }
                        }
                    } else { Task { await recorder.start() } }
                } label: {
                    Image(systemName: recorder.isRecording ? "arrow.up" : "mic.fill")
                        .font(.system(size: 17, weight: .bold)).foregroundStyle(Palette.onAccent)
                        .frame(width: 40, height: 40).background(Palette.orange, in: Circle())
                }
                .accessibilityLabel(recorder.isRecording ? "إرسال الرسالة الصوتية" : "تسجيل رسالة صوتية")
            } else {
                Button { model.send(text: draft); draft = "" } label: {
                    Image(systemName: "arrow.up").font(.system(size: 17, weight: .bold)).foregroundStyle(Palette.onAccent)
                        .frame(width: 40, height: 40).background(Palette.orange, in: Circle())
                }
                .accessibilityLabel("إرسال")
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(.bar)
        .toast($recorder.error)
    }

    private var endedBanner: some View {
        VStack(spacing: 10) {
            Text("انتهت هاي السالفة").font(.app(.subheadline, .semibold))
            Button("سالفة جديدة") { onLeave() }.buttonStyle(PrimaryButtonStyle())
        }
        .padding(16).background(.bar)
    }
}

struct ReportSheet: View {
    let onSubmit: (ReportReason, String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var reason: ReportReason?
    @State private var note = ""
    var body: some View {
        NavigationStack {
            Form {
                Section("سبب الإبلاغ") {
                    ForEach(ReportReason.allCases) { r in
                        Button { reason = r } label: {
                            HStack {
                                Text(r.title).foregroundStyle(Palette.text)
                                Spacer()
                                if reason == r { Image(systemName: "checkmark").foregroundStyle(Palette.accentText) }
                            }
                        }
                    }
                }
                Section { TextField("تفاصيل إضافية (اختياري)", text: $note, axis: .vertical).lineLimit(2...5) }
                    footer: { Text("فريقنا يراجع البلاغات خلال ٢٤ ساعة. راح ينحظر هذا الشخص عنك فوراً.") }
            }
            .navigationTitle("إبلاغ").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("إلغاء") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("إرسال") { if let reason { onSubmit(reason, note); dismiss() } }.disabled(reason == nil)
                }
            }
        }
        .presentationDetents([.large])
    }
}
