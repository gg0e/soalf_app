import SwiftUI
import AVFoundation

struct MessageRow: View {
    let message: Message
    let mine: Bool
    let model: ChatModel
    var showTime = true
    var onReport: () -> Void = {}
    var onReply: () -> Void = {}
    var onDelete: () -> Void = {}
    var onJump: (String) -> Void = { _ in }
    @State private var drag: CGFloat = 0

    var body: some View {
        HStack(alignment: .bottom) {
            if mine { Spacer(minLength: 56) }
            VStack(alignment: mine ? .trailing : .leading, spacing: 3) {
                if let r = message.replyTo, !message.isDeleted { quote(r) }
                content
                    .contextMenu { menu }
                if showTime { meta }
            }
            .offset(x: drag)
            // Swipe sideways to reply, like WhatsApp.
            .simultaneousGesture(
                DragGesture(minimumDistance: 20)
                    .onChanged { v in
                        guard !message.isDeleted, abs(v.translation.width) > abs(v.translation.height) else { return }
                        drag = max(-70, min(70, v.translation.width)) * 0.6
                    }
                    .onEnded { _ in
                        if abs(drag) > 35 { onReply() }
                        withAnimation(.snappy) { drag = 0 }
                    }
            )
            .sensoryFeedback(.impact(weight: .light), trigger: abs(drag) > 35)
            if !mine { Spacer(minLength: 56) }
        }
        // RTL: "leading" is the right edge. Incoming sits right, mine sits left (iOS Arabic convention).
        .environment(\.layoutDirection, .rightToLeft)
        .frame(maxWidth: .infinity, alignment: mine ? .trailing : .leading)
    }

    @ViewBuilder private var menu: some View {
        if !message.isDeleted && message.flagged != true {
            Button(action: onReply) { Label("رد", systemImage: "arrowshape.turn.up.left") }
        }
        if message.type == "text", let text = message.text, !message.isDeleted {
            Button { UIPasteboard.general.string = text } label: { Label("نسخ", systemImage: "doc.on.doc") }
        }
        if model.canDelete(message) {
            Button(role: .destructive, action: onDelete) { Label("حذف للجميع", systemImage: "trash") }
        }
        if !mine {
            Button(role: .destructive, action: onReport) { Label("إبلاغ عن الرسالة", systemImage: "exclamationmark.bubble") }
        }
    }

    private func quote(_ r: ReplyRef) -> some View {
        Button { onJump(r.id) } label: {
            HStack(spacing: 8) {
                Capsule().fill(Palette.orange).frame(width: 3)
                VStack(alignment: .leading, spacing: 1) {
                    Text(model.senderName(r.from)).font(.app(.caption, .semibold)).foregroundStyle(Palette.accentText)
                    Text(r.preview).font(.app(.caption)).foregroundStyle(Palette.secondary).lineLimit(2)
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .frame(maxWidth: 240, alignment: .leading)
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("رد على: \(r.preview)")
    }

    @ViewBuilder private var content: some View {
        if message.isDeleted {
            bubble {
                Label(mine ? "حذفت هاي الرسالة" : "انحذفت هاي الرسالة", systemImage: "trash.slash")
                    .font(.app(.subheadline)).italic().opacity(0.7)
            }
        } else if message.flagged == true {
            bubble { Label(flaggedText, systemImage: "nosign").font(.app(.subheadline)).foregroundStyle(mine ? Palette.onAccent : Palette.secondary) }
        } else {
            switch message.type {
            case "text":
                bubble { Text(message.text ?? "").font(.app(.body)) }
            case "voice":
                bubble { VoiceBubble(message: message, model: model, mine: mine) }
            case "image" where message.media?.secret == true:
                SecretBubble(message: message, model: model, mine: mine)
            case "image":
                RemoteImage(message: message, model: model)
                    .frame(maxWidth: 240, maxHeight: 300)
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            default:
                bubble { Text("رسالة غير مدعومة، حدّث التطبيق").font(.app(.subheadline)) }
            }
        }
    }

    private var flaggedText: String {
        switch message.flagReason {
        case "phone", "link", "handle": mine ? "انخفت: ممنوع أرقام أو روابط أو حسابات" : "انخفت رسالة فيها معلومات تواصل"
        default: "انحذفت لمخالفتها الإرشادات"
        }
    }

    private func bubble<C: View>(@ViewBuilder _ c: () -> C) -> some View {
        c()
            .foregroundStyle(mine ? Palette.onAccent : Palette.text)
            .padding(.horizontal, 14).padding(.vertical, 9)
            .background(mine ? Palette.outgoingBubble : Palette.incomingBubble,
                        in: UnevenRoundedRectangle(cornerRadii: .init(
                            topLeading: 20, bottomLeading: mine ? 20 : 6, bottomTrailing: mine ? 6 : 20, topTrailing: 20),
                            style: .continuous))
    }

    private var meta: some View {
        let readAt = model.chat?.readAt?[model.peerId ?? ""]?.dateValue()
        let read = readAt.map { (message.at?.dateValue() ?? .distantFuture) <= $0 } ?? false
        return HStack(spacing: 3) {
            Text(message.at?.dateValue() ?? .now, style: .time)
            if mine {
                Image(systemName: read ? "checkmark.circle.fill" : "checkmark.circle")
                    .foregroundStyle(read ? Palette.accentText : Palette.tertiary)
            }
        }
        .font(.app(.caption2)).foregroundStyle(Palette.secondary)
        .accessibilityLabel(mine ? (read ? "مقروءة" : "انرسلت") : "")
    }
}

/// Image shown only once the server has checked it; loaded through the Storage rules.
struct RemoteImage: View {
    let message: Message
    let model: ChatModel
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Palette.surface
                    .overlay {
                        VStack(spacing: 8) {
                            ProgressView()
                            if message.moderated != true { Text("جاري فحص الصورة…").font(.app(.caption)).foregroundStyle(Palette.secondary) }
                        }
                    }
                    .frame(width: 200, height: placeholderHeight)
            }
        }
        .task(id: message.moderated) {
            guard message.moderated == true, image == nil, let path = message.media?.path else { return }
            if let data = await model.mediaData(path) { image = UIImage(data: data) }
        }
        .accessibilityLabel("صورة")
    }

    private var placeholderHeight: CGFloat {
        guard let w = message.media?.width, let h = message.media?.height, w > 0 else { return 220 }
        return min(300, max(120, 200 * CGFloat(h) / CGFloat(w)))
    }
}

/// One-time photo: tap to open full screen once; afterwards it shows as "opened".
struct SecretBubble: View {
    let message: Message
    let model: ChatModel
    let mine: Bool
    @State private var shown: SecretImage?
    @State private var loading = false

    var body: some View {
        let opened = message.viewedAt != nil
        Button {
            guard !mine, !opened, !loading else { return }
            loading = true
            Task {
                if let img = await model.openSecret(message) { shown = SecretImage(image: img) }
                loading = false
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: opened ? "eye.slash" : "eye.fill").font(.system(size: 18, weight: .semibold))
                VStack(alignment: .leading, spacing: 2) {
                    Text(opened ? "انفتحت" : "صورة سرية").font(.app(.subheadline, .semibold))
                    Text(subtitle(opened)).font(.app(.caption)).opacity(0.75)
                }
                if loading { ProgressView().padding(.leading, 4) }
            }
            .foregroundStyle(mine ? Palette.onAccent : Palette.text)
            .padding(.horizontal, 14).padding(.vertical, 11)
            .background(mine ? Palette.orange : Palette.incomingBubble, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(.plain)
        .fullScreenCover(item: $shown) { SecretViewer(image: $0.image) }
    }

    private func subtitle(_ opened: Bool) -> String {
        if message.moderated != true && !opened { return "جاري الفحص…" }
        if mine { return opened ? "شافها الطرف الثاني" : "ما انشافت بعد" }
        return opened ? "ما تنشاف مرة ثانية" : "اضغط للمشاهدة، مرة وحدة"
    }
}

struct SecretImage: Identifiable {
    let id = UUID()
    let image: UIImage
}

struct SecretViewer: View {
    let image: UIImage
    @Environment(\.dismiss) private var dismiss
    @State private var captured = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            Image(uiImage: image).resizable().scaledToFit()
                .blur(radius: captured ? 60 : 0)
                .overlay { if captured { Label("تسجيل الشاشة شغال", systemImage: "record.circle").foregroundStyle(.white) } }
            VStack {
                HStack {
                    Spacer()
                    Button { dismiss() } label: {
                        Image(systemName: "xmark").font(.system(size: 17, weight: .bold)).foregroundStyle(.white)
                            .frame(width: 44, height: 44).background(.white.opacity(0.15), in: Circle())
                    }.accessibilityLabel("إغلاق")
                }
                Spacer()
                Text("هاي الصورة تختفي بعد ما تسكّرها").font(.app(.footnote)).foregroundStyle(.white.opacity(0.7))
            }
            .padding()
        }
        // Screen recording blurs the photo; a screenshot closes it.
        .onReceive(NotificationCenter.default.publisher(for: UIScreen.capturedDidChangeNotification)) { note in
            captured = (note.object as? UIScreen)?.isCaptured ?? captured
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.userDidTakeScreenshotNotification)) { _ in dismiss() }
        .onAppear { captured = Self.isCaptured }
        .task { try? await Task.sleep(for: .seconds(15)); dismiss() }
    }

    private static var isCaptured: Bool {
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.screen.isCaptured }.contains(true)
    }
}

// MARK: - Voice

@MainActor @Observable
final class VoicePlayer: NSObject, AVAudioPlayerDelegate {
    private(set) var playing = false
    private var player: AVAudioPlayer?

    func toggle(data: () async -> Data?) async {
        if playing { player?.pause(); playing = false; return }
        if player == nil {
            guard let d = await data(), let p = try? AVAudioPlayer(data: d) else { return }
            p.delegate = self
            player = p
        }
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
        try? AVAudioSession.sharedInstance().setActive(true)
        player?.play(); playing = true
    }

    func stop() { player?.stop(); playing = false }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in self.playing = false; self.player?.currentTime = 0 }
    }
}

struct VoiceBubble: View {
    let message: Message
    let model: ChatModel
    let mine: Bool
    @State private var player = VoicePlayer()
    private let bars: [CGFloat] = [6, 10, 16, 12, 20, 14, 8, 18, 22, 12, 9, 16, 20, 11, 7, 14, 18, 10, 6, 12, 16, 9]

    var body: some View {
        HStack(spacing: 10) {
            Button {
                Task {
                    guard message.moderated == true, let path = message.media?.path else { return }
                    await player.toggle { await model.mediaData(path) }
                }
            } label: {
                Image(systemName: player.playing ? "pause.fill" : "play.fill").font(.system(size: 14, weight: .bold))
                    .frame(width: 36, height: 36)
                    .background(mine ? Palette.onAccent.opacity(0.15) : Palette.orange.opacity(0.18), in: Circle())
            }
            .disabled(message.moderated != true)
            .accessibilityLabel(player.playing ? "إيقاف" : "تشغيل")
            HStack(spacing: 2) {
                ForEach(bars.indices, id: \.self) { i in Capsule().frame(width: 3, height: bars[i]).opacity(player.playing ? 1 : 0.6) }
            }
            .accessibilityHidden(true)
            Text(Duration.milliseconds(message.media?.durationMs ?? 0).formatted(.time(pattern: .minuteSecond)))
                .font(.app(.caption)).monospacedDigit()
        }
        .onDisappear { player.stop() }
    }
}

@MainActor @Observable
final class VoiceRecorder {
    struct Clip { let data: Data; let durationMs: Int }
    private(set) var isRecording = false
    private(set) var elapsed = 0
    var error: String?
    private var recorder: AVAudioRecorder?
    private var timer: Timer?
    private let url = FileManager.default.temporaryDirectory.appendingPathComponent("voice.m4a")

    func start() async {
        guard await AVAudioApplication.requestRecordPermission() else {
            error = "فعّل المايك من الإعدادات حتى ترسل رسائل صوتية"; return
        }
        do {
            try AVAudioSession.sharedInstance().setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
            try AVAudioSession.sharedInstance().setActive(true)
            recorder = try AVAudioRecorder(url: url, settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1,
                AVEncoderAudioQualityKey: AVAudioQuality.medium.rawValue,
            ])
            recorder?.record(forDuration: 120)
            isRecording = true; elapsed = 0
            timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    self.elapsed += 1
                    if self.recorder?.isRecording == false { self.timer?.invalidate() } // 2-minute cap reached: tap send
                }
            }
        } catch { self.error = "تعذّر تشغيل المايك" }
    }

    func stop() -> Clip? {
        guard let recorder, isRecording else { return nil }
        let ms = recorder.isRecording ? Int(recorder.currentTime * 1000) : elapsed * 1000
        recorder.stop(); finish()
        guard ms > 700, let data = try? Data(contentsOf: url) else { return nil }
        return Clip(data: data, durationMs: min(ms, 120_000))
    }

    func cancel() { recorder?.stop(); recorder?.deleteRecording(); finish() }

    private func finish() { timer?.invalidate(); timer = nil; isRecording = false; recorder = nil }
}
