import SwiftUI

/// Soalef "ليل" identity: orange with black (dark) and orange with white (light).
/// Every color resolves per appearance, so screens never hard-code a mode.
enum Palette {
    static let orange = Color(hex: 0xFF7A1A)

    static let background = Color(light: 0xFFFFFF, dark: 0x0B0B12)
    static let surface = Color(light: 0xF4F5F7, dark: 0x16161F)
    static let elevated = Color(light: 0xFFFFFF, dark: 0x1E1E2A)
    static let separator = Color(light: 0xE6E8EC, dark: 0x2A2A36)
    static let text = Color(light: 0x0F1115, dark: 0xF2F2F5)
    static let secondary = Color(light: 0x5B616E, dark: 0xA3A3B2)
    static let tertiary = Color(light: 0x9AA0AB, dark: 0x6E6E7E)
    /// Orange used for text and icons on the background: darker in light mode for 4.5:1 contrast.
    static let accentText = Color(light: 0xC2410C, dark: 0xFF8A33)
    /// Content drawn on an orange fill.
    static let onAccent = Color(hex: 0x0B0B12)
    static let incomingBubble = Color(light: 0xF1F2F5, dark: 0x1E1E2A)
    static let outgoingBubble = orange
    static let success = Color(light: 0x16753A, dark: 0x34D399)
    static let danger = Color(light: 0xD92D20, dark: 0xFF6B5E)
}

enum Metrics {
    static let pad: CGFloat = 20
    static let radius: CGFloat = 20
    static let buttonHeight: CGFloat = 54
}

extension Font {
    /// SF Arabic, Apple's system face: native rendering, Dynamic Type, zero licensing.
    static func app(_ style: Font.TextStyle, _ weight: Font.Weight = .regular) -> Font {
        .system(style, design: .default).weight(weight)
    }
}

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: alpha)
    }

    init(light: UInt32, dark: UInt32) {
        self.init(UIColor { trait in
            let hex = trait.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: CGFloat((hex >> 16) & 0xFF) / 255,
                           green: CGFloat((hex >> 8) & 0xFF) / 255,
                           blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        })
    }
}

/// User choice in Settings: follow the system, or force light/dark.
enum AppearanceMode: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var title: String {
        switch self { case .system: "تلقائي"; case .light: "نهاري"; case .dark: "ليلي" }
    }
    var colorScheme: ColorScheme? {
        switch self { case .system: nil; case .light: .light; case .dark: .dark }
    }
}
