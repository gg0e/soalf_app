import SwiftUI
import AVFoundation

struct MessageRow: View {
    let message: Message
    let mine: Bool
    let model: ChatModel

    var body: some View {
        HStack(alignment: .bottom) {
            if mine { Spacer(minLength: 56) }
            VStack(alignment: mine ? .trailing : .leading, spacing: 3) {
                content
                if mine, message.id == model.messages.last(where: { $0.from == model.me })?.id {
                    statusLine
                }
            }
            if !mine { Spacer(minLength: 56) }
        }
        // RTL: "leading" is the right edge. Incoming sits right, mine sits left (iOS Arabic convention).
        .environment(\.layoutDirection, .rightToLeft)
        .frame(maxWidth: .infinity, alignment: mine ? .trailing : .leading)
    }

    @ViewBuilder private var content: some View {
        if message.flagged == true {
            bubble { Label("انحذف لمخالفته الشروط", systemImage: "nosign").font(.app(.subheadline)).foregroundStyle(Palette.secondary) }
        } else {
            switch message.type {
            case "text":
                bubble { Text(message.text ?? "").font(.app(.body)).textSelection(.enabled) }
            case "voice":
                bubble { VoiceBubble(message: message, model: model, mine: mine) }
            case "image" where message.media?.secret == true:
                SecretBubble(message: message, model: model, mine: mine)
            case "image":
                RemoteImage(path: message.media?.path ?? "", model: model)
                    .frame(maxWidth: 240, maxHeight: 300)
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            default:
                bubble { Text("رسالة غير مدعومة").font(.app(.subheadline)) }
            }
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

    private var statusLine: some View {
        let readAt = model.chat?.readAt?[model.chat?.peer(of: model.me) ?? ""]?.dateValue()
        let read = readAt != nil && (message.at?.dateValue() ?? .distantFuture) <= readAt!
        return HStack(spacing: 3) {
            Text(message.at?.dateValue() ?? .now, style: .time)
            Image(systemName: read ? "checkmark.circle.fill" : "checkmark.circle")
                .foregroundStyle(read ? Palette.accentText : Palette.tertiary)
        }
        .font(.app(.caption2)).foregroundStyle(Palette.secondary)
        .accessibilityLabel(read ? "مقروءة" : "انرسلت")
    }
}

struct RemoteImage: View {
    let path: String
    let model: ChatModel
    @State private var url: URL?
    var body: some View {
        AsyncImage(url: url) { phase in
            if let img = phase.image { img.resizable().scaledToFill() }
            else { Palette.surface.overlay(ProgressView()).frame(width: 200, height: 220) }
        }
        .task(id: path) { url = await model.mediaURL(path) }
    }
}

/// One-time photo: tap to open full screen once; afterwards it shows as "opened".
struct SecretBubble: View {
    let message: Message
    let model: ChatModel
    let mine: Bool
    @State private var openURL: URL?
    @State private var loading = false

    var body: some View {
        let opened = message.viewedAt != nil
        Button {
            guard !mine, !opened else { return }
            loading = true
            Task { openURL = await model.openSecret(message); loading = false }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: opened ? "eye.slash" : "eye.fill").font(.system(size: 18, weight: .semibold))
                VStack(alignment: .leading, spacing: 2) {
                    Text(opened ? "انفتحت" : "صورة سرية").font(.app(.subheadline, .semibold))
                    Text(mine ? (opened ? "شافها الطرف الثاني" : "ما انشافت بعد") : (opened ? "ما تنشاف مرة ثانية" : "اضغط للمشاهدة، مرة وحدة"))
                        .font(.app(.caption)).opacity(0.75)
                }
                if loading { ProgressView().padding(.leading, 4) }
            }
            .foregroundStyle(mine ? Palette.onAccent : Palette.text)
            .padding(.horizontal, 14).padding(.vertical, 11)
            .background(mine ? Palette.orange : Palette.incomingBubble, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(.plain)
        .fullScreenCover(item: $openURL) { url in SecretViewer(url: url) }
    }
}

extension URL: @retroactive Identifiable { public var id: String { absoluteString } }

struct SecretViewer: View {
    let url: URL
    @Environment(\.dismiss) private var dismiss
    @State private var captured = false
    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            AsyncImage(url: url) { $0.resizable().scaledToFit() } placeholder: { ProgressView().tint(.white) }
                .blur(radius: captured ? 40 : 0)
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
        // Screen recording hides the photo; screenshots are discouraged by the auto-close below.
        .onReceive(NotificationCenter.default.publisher(for: UIScreen.capturedDidChangeNotification)) { _ in
            captured = UIScreen.main.isCaptured
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.userDidTakeScreenshotNotification)) { _ in dismiss() }
        .onAppear { captured = UIScreen.main.isCaptured }
        .task { try? await Task.sleep(for: .seconds(15)); dismiss() }
    }
}

struct VoiceBubble: View {
    let message: Message
    let model: ChatModel
    let mine: Bool
    @State private var player: AVPlayer?
    @State private var playing = false
    private let bars: [CGFloat] = [6, 10, 16, 12, 20, 14, 8, 18, 22, 12, 9, 16, 20, 11, 7, 14, 18, 10, 6, 12, 16, 9]

    var body: some View {
        HStack(spacing: 10) {
            Button {
                Task { await toggle() }
            } label: {
                Image(systemName: playing ? "pause.fill" : "play.fill").font(.system(size: 14, weight: .bold))
                    .frame(width: 32, height: 32)
                    .background(mine ? Palette.onAccent.opacity(0.15) : Palette.orange.opacity(0.18), in: Circle())
            }
            .accessibilityLabel(playing ? "إيقاف" : "تشغيل")
            HStack(spacing: 2) {
                ForEach(bars.indices, id: \.self) { i in Capsule().frame(width: 3, height: bars[i]).opacity(playing ? 1 : 0.6) }
            }
            .accessibilityHidden(true)
            Text(Duration.milliseconds(message.media?.durationMs ?? 0).formatted(.time(pattern: .minuteSecond)))
                .font(.app(.caption)).monospacedDigit()
        }
    }

    private func toggle() async {
        if playing { player?.pause(); playing = false; return }
        if player == nil, let path = message.media?.path, let url = await model.mediaURL(path) {
            try? AVAudioSession.sharedInstance().setCategory(.playback)
            player = AVPlayer(url: url)
            NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: player?.currentItem, queue: .main) { _ in
                playing = false; player?.seek(to: .zero)
            }
        }
        player?.play(); playing = true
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
                Task { @MainActor in self?.elapsed += 1 }
            }
        } catch { self.error = "تعذّر تشغيل المايك" }
    }

    func stop() -> Clip? {
        guard let recorder, isRecording else { return nil }
        let ms = Int(recorder.currentTime * 1000)
        recorder.stop(); finish()
        guard ms > 700, let data = try? Data(contentsOf: url) else { return nil }
        return Clip(data: data, durationMs: ms)
    }

    func cancel() { recorder?.stop(); recorder?.deleteRecording(); finish() }

    private func finish() { timer?.invalidate(); timer = nil; isRecording = false; recorder = nil }
}
