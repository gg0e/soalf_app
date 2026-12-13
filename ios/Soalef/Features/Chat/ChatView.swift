import SwiftUI
import PhotosUI

struct ChatView: View {
    @Environment(Session.self) private var session
    @Environment(Router.self) private var router
    @Environment(\.dismiss) private var dismiss
    @State private var model: ChatModel?
    let chatId: String
    /// Starts a new search after leaving (set when opened from the match screen).
    var onNext: (() -> Void)?

    var body: some View {
        Group {
            if let model {
                ChatScreen(model: model, onLeave: { dismiss() }, onNext: {
                    dismiss()
                    Task {
                        try? await Task.sleep(for: .milliseconds(450))
                        if let onNext { onNext() } else { router.startNewMatch() }
                    }
                })
            } else { ProgressView() }
        }
        .onAppear {
            if model == nil, let uid = session.uid { model = ChatModel(chatId: chatId, me: uid) }
            model?.start()
            router.activeChatId = chatId
        }
        .onDisappear {
            model?.stop()
            if router.activeChatId == chatId { router.activeChatId = nil }
        }
        .toolbar(.hidden, for: .tabBar)
    }
}

private struct ChatScreen: View {
    @Bindable var model: ChatModel
    let onLeave: () -> Void
    let onNext: () -> Void
    @State private var draft = ""
    @State private var reportTarget: ReportTarget?
    @State private var confirmSkip = false
    @State private var confirmBlock = false
    @State private var photoItem: PhotosPickerItem?
    @State private var sendSecret = false
    @State private var showPicker = false
    @State private var showCamera = false
    @State private var recorder = VoiceRecorder()
    @State private var scrolledID: String?
    @State private var deleteTarget: Message?
    @State private var highlighted: String?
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
        .sheet(item: $reportTarget) { target in
            ReportSheet { reason, note in
                Task { await model.report(reason, note: note, messageId: target.messageId); onLeave() }
            }
        }
        .confirmationDialog("تنهي السالفة؟", isPresented: $confirmSkip, titleVisibility: .visible) {
            Button("إنهاء والبحث عن غيره", role: .destructive) { Task { await model.skip(); onNext() } }
        }
        .confirmationDialog("تحذف الرسالة للطرفين؟", isPresented: Binding(get: { deleteTarget != nil }, set: { if !$0 { deleteTarget = nil } }), titleVisibility: .visible) {
            Button("حذف للجميع", role: .destructive) {
                if let m = deleteTarget { Task { await model.delete(m) } }
                deleteTarget = nil
            }
        }
        .confirmationDialog("تحظر هذا الشخص؟ ما راح يگدر يكلمك أو يطلعلك بعد.", isPresented: $confirmBlock, titleVisibility: .visible) {
            Button("حظر", role: .destructive) { Task { await model.block(); onLeave() } }
        }
        .photosPicker(isPresented: $showPicker, selection: $photoItem, matching: .images)
        .fullScreenCover(isPresented: $showCamera) {
            CameraPicker { image in Task { await model.sendImage(image, secret: sendSecret) } }.ignoresSafeArea()
        }
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self), let img = UIImage(data: data) {
                    await model.sendImage(img, secret: sendSecret)
                }
                photoItem = nil
            }
        }
        .onChange(of: draft) { _, new in if !new.isEmpty { model.userIsTyping() } }
        .toast($model.error)
        .toast($model.notice)
    }

    // MARK: Header

    @ToolbarContentBuilder private var header: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            HStack(spacing: 10) {
                MaskAvatar(seed: model.peer?.avatar ?? 0, size: 34, online: model.peer?.isOnline == true)
                VStack(alignment: .leading, spacing: 0) {
                    Text(model.peer?.displayName ?? "…").font(.app(.subheadline, .semibold)).lineLimit(1)
                    TimelineView(.periodic(from: .now, by: 1)) { ctx in
                        if let peer = model.peerId, model.chat?.isTyping(peer, now: ctx.date) == true {
                            Text("يكتب…").font(.app(.caption)).foregroundStyle(Palette.accentText)
                        } else if let p = model.peer {
                            Text(p.isBot ? "بوت تجريبي" : "\(Countries.flag(p.country)) \(p.countryName)\(p.age.map { " · \($0)" } ?? "")")
                                .font(.app(.caption)).foregroundStyle(Palette.secondary)
                        }
                    }
                }
            }
            .accessibilityElement(children: .combine)
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            if !model.isFriend && model.chat?.kind == "random" && model.peer?.isBot != true {
                Button { Task { await model.addFriend() } } label: { Image(systemName: model.requestSent ? "person.badge.clock" : "person.badge.plus") }
                    .disabled(model.requestSent).accessibilityLabel("إضافة صديق")
            }
            Menu {
                if model.chat?.kind == "random" && model.chat?.isActive == true {
                    Button { confirmSkip = true } label: { Label("سالفة جديدة", systemImage: "forward.fill") }
                }
                Button { reportTarget = ReportTarget(messageId: nil) } label: { Label("إبلاغ", systemImage: "exclamationmark.bubble") }
                Button(role: .destructive) { confirmBlock = true } label: { Label("حظر", systemImage: "hand.raised") }
            } label: { Image(systemName: "ellipsis.circle") }
                .accessibilityLabel("خيارات")
        }
    }

    // MARK: Messages

    private var messagesList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    Text("بدأت السالفة. احترم الطرف الثاني، وبلّغ عن أي إساءة.")
                        .font(.app(.caption)).foregroundStyle(Palette.secondary)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(Palette.surface, in: Capsule()).padding(.vertical, 12)
                    ForEach(Array(model.messages.enumerated()), id: \.element.id) { i, m in
                        let prev = i > 0 ? model.messages[i - 1] : nil
                        let next = i + 1 < model.messages.count ? model.messages[i + 1] : nil
                        if let day = m.at?.dateValue(), prev.flatMap({ $0.at?.dateValue() }).map({ !Calendar.current.isDate($0, inSameDayAs: day) }) ?? true {
                            DaySeparator(date: day)
                        }
                        MessageRow(message: m, mine: m.from == model.me, model: model,
                                   showTime: next?.from != m.from || next.map { gap($0, m) > 300 } ?? true,
                                   onReport: { reportTarget = ReportTarget(messageId: m.id) },
                                   onReply: { model.replyingTo = m; focused = true },
                                   onDelete: { deleteTarget = m },
                                   onJump: { id in
                                       withAnimation(.snappy) { proxy.scrollTo(id, anchor: .center) }
                                       highlighted = id
                                       Task { try? await Task.sleep(for: .seconds(1.2)); highlighted = nil }
                                   })
                            .background(highlighted == m.id ? Palette.orange.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 14))
                            .padding(.top, prev?.from == m.from ? 2 : 8)
                            .id(m.id ?? "")
                    }
                    if model.uploading {
                        HStack { ProgressView().padding(12); Spacer() }
                    }
                }
                .scrollTargetLayout()
                .padding(.horizontal, 12).padding(.bottom, 8)
            }
            .scrollPosition(id: $scrolledID, anchor: .bottom)
            .scrollDismissesKeyboard(.interactively)
            .defaultScrollAnchor(.bottom)
            .onChange(of: model.messages.count) { old, _ in
                // Follow new messages only when already at the bottom (or when I sent one).
                let last = model.messages.last
                if old == 0 || atBottom(before: old) || last?.from == model.me {
                    withAnimation(.snappy) { proxy.scrollTo(last?.id ?? "", anchor: .bottom) }
                }
            }
            .overlay(alignment: .bottomLeading) {
                if !atBottom(before: model.messages.count) {
                    Button { withAnimation(.snappy) { proxy.scrollTo(model.messages.last?.id ?? "", anchor: .bottom) } } label: {
                        Image(systemName: "chevron.down").font(.system(size: 15, weight: .bold)).foregroundStyle(Palette.text)
                            .frame(width: 40, height: 40)
                            .background(Palette.elevated, in: Circle())
                            .shadow(color: .black.opacity(0.15), radius: 6, y: 2)
                    }
                    .padding(14).transition(.scale.combined(with: .opacity))
                    .accessibilityLabel("آخر رسالة")
                }
            }
        }
    }

    private func gap(_ a: Message, _ b: Message) -> TimeInterval {
        guard let x = a.at?.dateValue(), let y = b.at?.dateValue() else { return 0 }
        return abs(x.timeIntervalSince(y))
    }

    private func atBottom(before count: Int) -> Bool {
        guard let scrolledID, count > 0 else { return true }
        let ids = model.messages.prefix(count).suffix(3).compactMap(\.id)
        return ids.contains(scrolledID)
    }

    private var startersRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(starters, id: \.self) { s in
                    Button(s) { model.send(text: s) }
                        .font(.app(.subheadline)).foregroundStyle(Palette.text)
                        .padding(.horizontal, 14).frame(minHeight: 36)
                        .background(Palette.surface, in: Capsule())
                }
            }
            .padding(.horizontal, 12)
        }
        .padding(.vertical, 6)
    }

    // MARK: Composer

    private var unlocked: Bool { model.chat?.mediaUnlocked == true }

    private var composer: some View {
        VStack(spacing: 0) {
            if let r = model.replyingTo { replyBar(r) }
            composerRow
        }
        .background(.bar)
    }

    private func replyBar(_ r: Message) -> some View {
        HStack(spacing: 10) {
            Capsule().fill(Palette.orange).frame(width: 3, height: 34)
            VStack(alignment: .leading, spacing: 1) {
                Text("رد على \(model.senderName(r.from))").font(.app(.caption, .semibold)).foregroundStyle(Palette.accentText)
                Text(r.quotePreview).font(.app(.caption)).foregroundStyle(Palette.secondary).lineLimit(1)
            }
            Spacer()
            Button { model.replyingTo = nil } label: {
                Image(systemName: "xmark.circle.fill").font(.system(size: 20)).foregroundStyle(Palette.tertiary)
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("إلغاء الرد")
        }
        .padding(.leading, 16).padding(.top, 4)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    private var composerRow: some View {
        HStack(alignment: .bottom, spacing: 8) {
            Menu {
                if unlocked {
                    Button { sendSecret = false; showCamera = true } label: { Label("الكاميرا", systemImage: "camera") }
                        .disabled(!UIImagePickerController.isSourceTypeAvailable(.camera))
                    Button { sendSecret = false; showPicker = true } label: { Label("صورة", systemImage: "photo") }
                    Button { sendSecret = true; showPicker = true } label: { Label("صورة سرية (تنشاف مرة وحدة)", systemImage: "eye.slash") }
                } else {
                    let mine = model.chat?.messagesToUnlock(model.me) ?? Chat.mediaUnlockCount
                    let theirs = model.peerId.flatMap { model.chat?.messagesToUnlock($0) } ?? Chat.mediaUnlockCount
                    Text(mine > 0 ? "الصور والصوت تنفتح بعد ما ترسل \(mine) رسائل بعد" : "تنفتح الصور لما الطرف الثاني يرسل \(theirs) رسائل بعد")
                }
            } label: {
                Image(systemName: unlocked ? "plus" : "lock.fill").font(.system(size: unlocked ? 20 : 16, weight: .semibold))
                    .foregroundStyle(unlocked ? Palette.text : Palette.tertiary)
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel(unlocked ? "إرفاق" : "المرفقات مقفولة")

            if recorder.isRecording {
                HStack {
                    Circle().fill(Palette.danger).frame(width: 8, height: 8)
                    Text(Duration.seconds(recorder.elapsed).formatted(.time(pattern: .minuteSecond))).monospacedDigit()
                    Spacer()
                    Button("إلغاء") { recorder.cancel() }.foregroundStyle(Palette.danger)
                }
                .font(.app(.body)).padding(.horizontal, 14).frame(minHeight: 44)
                .background(Palette.surface, in: Capsule())
            } else {
                TextField("اكتب رسالة", text: $draft, axis: .vertical)
                    .lineLimit(1...5).focused($focused)
                    .padding(.horizontal, 14).padding(.vertical, 11)
                    .background(Palette.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            }

            if draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Button {
                    if recorder.isRecording {
                        if let clip = recorder.stop() {
                            Task { await model.send(media: clip.data, type: "voice", contentType: "audio/m4a", ext: "m4a", secret: false, durationMs: clip.durationMs) }
                        }
                    } else if unlocked {
                        Task { await recorder.start() }
                    } else {
                        model.notice = "الرسائل الصوتية تنفتح بعد ما كل واحد منكم يرسل \(Chat.mediaUnlockCount) رسائل"
                    }
                } label: {
                    Image(systemName: recorder.isRecording ? "arrow.up" : "mic.fill")
                        .font(.system(size: 17, weight: .bold)).foregroundStyle(Palette.onAccent)
                        .frame(width: 44, height: 44).background(Palette.orange.opacity(unlocked || recorder.isRecording ? 1 : 0.45), in: Circle())
                }
                .accessibilityLabel(recorder.isRecording ? "إرسال الرسالة الصوتية" : "تسجيل رسالة صوتية")
            } else {
                Button { model.send(text: draft); draft = "" } label: {
                    Image(systemName: "arrow.up").font(.system(size: 17, weight: .bold)).foregroundStyle(Palette.onAccent)
                        .frame(width: 44, height: 44).background(Palette.orange, in: Circle())
                }
                .accessibilityLabel("إرسال")
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .animation(.snappy, value: model.replyingTo?.id)
        .sensoryFeedback(.impact(weight: .light), trigger: model.messages.count)
        .toast($recorder.error)
    }

    private var endedBanner: some View {
        VStack(spacing: 10) {
            Text("انتهت هاي السالفة").font(.app(.subheadline, .semibold))
            Button("سالفة جديدة") { onNext() }.buttonStyle(PrimaryButtonStyle())
        }
        .padding(16).background(.bar)
    }
}

private struct ReportTarget: Identifiable {
    let messageId: String?
    var id: String { messageId ?? "chat" }
}

private struct DaySeparator: View {
    let date: Date
    var body: some View {
        Text(label)
            .font(.app(.caption, .medium)).foregroundStyle(Palette.secondary)
            .padding(.horizontal, 10).padding(.vertical, 4)
            .background(Palette.surface, in: Capsule())
            .padding(.vertical, 10)
    }
    private var label: String {
        let cal = Calendar.current
        if cal.isDateInToday(date) { return "اليوم" }
        if cal.isDateInYesterday(date) { return "أمس" }
        return date.formatted(.dateTime.weekday(.wide).day().month(.wide))
    }
}

/// Camera capture for a single photo.
struct CameraPicker: UIViewControllerRepresentable {
    let onImage: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let c = UIImagePickerController()
        c.sourceType = .camera
        c.cameraCaptureMode = .photo
        c.delegate = context.coordinator
        return c
    }
    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: CameraPicker
        init(_ parent: CameraPicker) { self.parent = parent }
        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let image = info[.originalImage] as? UIImage { parent.onImage(image) }
            parent.dismiss()
        }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { parent.dismiss() }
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
