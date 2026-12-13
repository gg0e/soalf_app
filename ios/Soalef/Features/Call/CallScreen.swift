import SwiftUI
import FirebaseFirestore

/// The in-app screen of the active call. Ringing for incoming calls is the system's CallKit UI.
struct CallScreen: View {
    let call: CallManager.Active
    @State private var profile: Profile?

    private var model: CallModel? { call.model }

    var body: some View {
        VStack(spacing: 18) {
            Spacer()
            MaskAvatar(seed: profile?.avatar ?? 0, size: 120)
            Text(profile?.displayName ?? call.name).font(.app(.title, .bold))
            Text(statusText).font(.app(.body)).foregroundStyle(Palette.secondary).monospacedDigit()
                .contentTransition(.numericText())
            Spacer()
            HStack(spacing: 28) {
                control(model?.muted == true ? "mic.slash.fill" : "mic.fill", "كتم", on: model?.muted == true) {
                    CallManager.shared.setMuted(!(model?.muted ?? false))
                }
                Button { CallManager.shared.hangUp() } label: {
                    Image(systemName: "phone.down.fill").font(.system(size: 26, weight: .bold)).foregroundStyle(.white)
                        .frame(width: 76, height: 76).background(Palette.danger, in: Circle())
                }
                .accessibilityLabel("إنهاء المكالمة")
                control("speaker.wave.2.fill", "السماعة", on: model?.speaker == true) { model?.speaker.toggle() }
            }
            .padding(.bottom, 40)
        }
        .frame(maxWidth: .infinity)
        .background(Palette.background.ignoresSafeArea())
        .sensoryFeedback(.success, trigger: model?.state == .live)
        .task { profile = try? await Firestore.firestore().document("profiles/\(call.peer)").getDocument().data(as: Profile.self) }
    }

    private var statusText: String {
        switch model?.state {
        case .live: Duration.seconds(model?.seconds ?? 0).formatted(.time(pattern: .minuteSecond))
        case .ringing: "يرن…"
        case .ended(let r): r
        default: "جارٍ الاتصال…"
        }
    }

    private func control(_ icon: String, _ label: String, on: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 22, weight: .semibold))
                .foregroundStyle(on ? Palette.onAccent : Palette.text)
                .frame(width: 64, height: 64).background(on ? Palette.orange : Palette.surface, in: Circle())
        }
        .accessibilityLabel(label)
    }
}
