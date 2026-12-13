import SwiftUI
import AuthenticationServices

struct WelcomeView: View {
    @Environment(Session.self) private var session
    @Environment(\.colorScheme) private var scheme
    @State private var error: String?
    @State private var busy = false

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 24)
            ZStack {
                LogoMark(stroke: Palette.text, mask: Palette.orange)
                    .frame(width: 120)
            }
            .frame(height: 220)

            VStack(spacing: 10) {
                Text("سولف مع غريب").font(.app(.largeTitle, .bold))
                Text("بلا أسماء، بلا أحكام.\nسالفة وحدة ممكن تصير صداقة.")
                    .font(.app(.body)).foregroundStyle(Palette.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(.top, 24)

            Spacer()

            VStack(spacing: 12) {
                SignInWithAppleButton(.continue) { session.prepareAppleRequest($0) } onCompletion: { result in
                    run { try await session.completeApple(result) }
                }
                .signInWithAppleButtonStyle(scheme == .dark ? .white : .black)
                .frame(height: Metrics.buttonHeight)
                .clipShape(Capsule())

                Button { run { try await session.signInWithGoogle() } } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "g.circle.fill").font(.system(size: 20))
                        Text("المتابعة مع Google")
                    }
                }
                .buttonStyle(SecondaryButtonStyle())

                Text(legal)
                    .font(.app(.footnote)).foregroundStyle(Palette.secondary)
                    .multilineTextAlignment(.center).padding(.top, 4)
                    .tint(Palette.accentText)
            }
            .disabled(busy)
            .padding(.horizontal, 24).padding(.bottom, 16)
        }
        .overlay { if busy { ProgressView().controlSize(.large) } }
        .toast($error)
    }

    private var legal: AttributedString {
        var s = AttributedString("بالمتابعة أنت توافق على شروط الاستخدام وسياسة الخصوصية، وتأكد إن عمرك ١٨ سنة أو أكثر. ما نتسامح مع المحتوى المسيء أو المستخدمين المسيئين.")
        if let r = s.range(of: "شروط الاستخدام") { s[r].link = Links.terms; s[r].underlineStyle = .single }
        if let r = s.range(of: "سياسة الخصوصية") { s[r].link = Links.privacy; s[r].underlineStyle = .single }
        return s
    }

    private func run(_ work: @escaping () async throws -> Void) {
        busy = true
        Task {
            do { try await work() } catch { self.error = error.localizedDescription }
            busy = false
        }
    }
}

enum Links {
    static let terms = URL(string: "https://soalef.app/terms")!
    static let privacy = URL(string: "https://soalef.app/privacy")!
    static let support = URL(string: "mailto:support@soalef.app")!
    static let guidelines = URL(string: "https://soalef.app/guidelines")!
}
