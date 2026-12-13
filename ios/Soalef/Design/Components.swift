import SwiftUI

// MARK: - Buttons

struct PrimaryButtonStyle: ButtonStyle {
    var fill: Color = Palette.orange
    var foreground: Color = Palette.onAccent
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.app(.headline, .semibold))
            .frame(maxWidth: .infinity, minHeight: Metrics.buttonHeight)
            .foregroundStyle(foreground)
            .background(fill, in: Capsule())
            .opacity(configuration.isPressed ? 0.85 : 1)
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.snappy(duration: 0.15), value: configuration.isPressed)
    }
}

struct SecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.app(.headline, .medium))
            .frame(maxWidth: .infinity, minHeight: Metrics.buttonHeight)
            .foregroundStyle(Palette.text)
            .background(Palette.surface, in: Capsule())
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

/// Round icon button, 44pt touch target (HIG).
struct IconButton: View {
    let systemName: String
    let label: String
    var filled = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(filled ? Palette.onAccent : Palette.text)
                .frame(width: 44, height: 44)
                .background(filled ? Palette.orange : Palette.surface, in: Circle())
        }
        .accessibilityLabel(label)
    }
}

// MARK: - Logo & avatar

/// The Soalef mark: a speech bubble whose base is the letter «س», with a mask inside.
struct LogoMark: View {
    var stroke: Color = Palette.text
    var mask: Color = Palette.orange
    var body: some View {
        Canvas { ctx, size in
            let s = size.width / 660, ox: CGFloat = -165, oy: CGFloat = -176
            func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: (x + ox) * s, y: (y + oy) * s) }
            var path = Path()
            path.move(to: p(470, 590)); path.addLine(to: p(470, 610))
            path.addQuadCurve(to: p(550, 670), control: p(470, 670)); path.addQuadCurve(to: p(630, 610), control: p(630, 670))
            path.addLine(to: p(630, 590)); path.addLine(to: p(630, 610))
            path.addQuadCurve(to: p(712, 670), control: p(630, 670)); path.addQuadCurve(to: p(794, 610), control: p(794, 670))
            path.addLine(to: p(794, 480))
            path.addCurve(to: p(515, 264), control1: p(794, 350), control2: p(670, 264))
            path.addCurve(to: p(237, 480), control1: p(360, 264), control2: p(237, 360))
            path.addCurve(to: p(305, 655), control1: p(237, 560), control2: p(262, 615))
            path.addLine(to: p(272, 788)); path.addLine(to: p(390, 712))
            path.addQuadCurve(to: p(470, 610), control: p(470, 680))
            ctx.stroke(path, with: .color(stroke), style: StrokeStyle(lineWidth: 62 * s, lineCap: .round, lineJoin: .round))

            // Mask, centred at (516, 466) scaled 1.14 around its own centre (530, 555).
            func m(_ x: CGFloat, _ y: CGFloat) -> CGPoint { p(516 + (x - 530) * 1.14, 466 + (y - 555) * 1.14) }
            var mask = Path()
            mask.move(to: m(395, 505))
            mask.addCurve(to: m(530, 520), control1: m(440, 490), control2: m(500, 495))
            mask.addCurve(to: m(665, 505), control1: m(560, 495), control2: m(620, 490))
            mask.addCurve(to: m(590, 618), control1: m(670, 560), control2: m(640, 615))
            mask.addCurve(to: m(530, 600), control1: m(560, 620), control2: m(545, 600))
            mask.addCurve(to: m(470, 618), control1: m(515, 600), control2: m(500, 620))
            mask.addCurve(to: m(395, 505), control1: m(420, 615), control2: m(390, 560))
            for c in [m(472, 553), m(588, 553)] {
                mask.addEllipse(in: CGRect(x: c.x - 34 * 1.14 * s, y: c.y - 17 * 1.14 * s, width: 68 * 1.14 * s, height: 34 * 1.14 * s))
            }
            ctx.fill(mask, with: .color(self.mask), style: FillStyle(eoFill: true))
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
    }
}

/// Anonymous avatar: a coloured disc with a small mask. Nobody uploads a face.
struct MaskAvatar: View {
    let seed: Int
    var size: CGFloat = 44
    var online = false
    static let tones: [(UInt32, UInt32)] = [
        (0xFF7A1A, 0x0B0B12), (0x26262F, 0xFF8A33), (0xFFE1C7, 0xC2410C), (0xDCE6FF, 0x2F4BD6),
        (0xE3F4E8, 0x16753A), (0xF3E1FF, 0x7A2BC2), (0xFFE4E6, 0xBE123C), (0x3A3A48, 0xFFB27A),
    ]
    var body: some View {
        let tone = Self.tones[abs(seed) % Self.tones.count]
        ZStack(alignment: .bottomLeading) {
            Circle().fill(Color(hex: tone.0))
                .overlay(Image(systemName: "theatermasks.fill").font(.system(size: size * 0.38)).foregroundStyle(Color(hex: tone.1)))
                .frame(width: size, height: size)
            if online {
                Circle().fill(Palette.success).frame(width: size * 0.26, height: size * 0.26)
                    .overlay(Circle().stroke(Palette.background, lineWidth: 2.5))
            }
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Misc

struct GemBadge: View {
    let count: Int
    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "diamond.fill").font(.system(size: 12, weight: .bold)).foregroundStyle(Palette.accentText)
            Text(count, format: .number).font(.app(.subheadline, .semibold)).monospacedDigit()
        }
        .padding(.horizontal, 12).frame(height: 34)
        .background(Palette.surface, in: Capsule())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("رصيد المجوهرات \(count)")
    }
}

struct SectionCard<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        VStack(spacing: 0) { content }
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

struct Toast: ViewModifier {
    @Binding var message: String?
    func body(content: Content) -> some View {
        content.overlay(alignment: .top) {
            if let message {
                Text(message)
                    .font(.app(.subheadline, .medium))
                    .foregroundStyle(Palette.background)
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(Palette.text, in: Capsule())
                    .padding(.top, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .task(id: message) {
                        try? await Task.sleep(for: .seconds(2.5))
                        withAnimation { self.message = nil }
                    }
            }
        }
        .animation(.snappy, value: message)
    }
}

extension View {
    func toast(_ message: Binding<String?>) -> some View { modifier(Toast(message: message)) }
}
