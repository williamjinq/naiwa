import SwiftUI

enum StickerTheme {
    // Sunny butter-yellow + warm notebook cream palette
    static let cream = Color(hex: 0xFFFBF0)
    static let paper = Color(hex: 0xFFF7E2)
    static let surface = Color.white
    static let ink = Color(hex: 0x2B2235)
    static let softInk = Color(hex: 0x7A6F86)
    static let hairline = Color(hex: 0xF3E7C9)

    // Primary Naiwa yellow brand accent
    static let naiwaYellow = Color(hex: 0xFFC933)
    static let naiwaDeep = Color(hex: 0xF5B700)
    static let naiwaGlow = Color(hex: 0xFFE58F)
    static let accentText = Color(hex: 0xC97D00)

    // Secondary & Sticker Colors
    static let tomato = Color(hex: 0xFF6B57)
    static let frogCream = Color(hex: 0xFFF0B3)
    static let frogGold = Color(hex: 0xFFD23F)
    static let frogCaramel = Color(hex: 0xC98A1A)
    static let butter = Color(hex: 0xFFD65A)
    static let blush = Color(hex: 0xFFC2CF)
    static let mint = Color(hex: 0x8FD9B6)
    static let sky = Color(hex: 0x9CC8FF)
    static let lilac = Color(hex: 0xC9B6FF)
    static let peach = Color(hex: 0xFFE5A3)
    static let emerald = Color(hex: 0x3BBF7F)

    static let charcoalTop = Color(hex: 0x2A2A2E)
    static let charcoalBottom = Color(hex: 0x121214)
    static let flipTile = Color(hex: 0x3A3A40)

    static let airmailRed = Color(hex: 0xE8423F)
    static let airmailBlue = Color(hex: 0x2F5FD0)

    static func color(for token: StickerColorToken) -> Color {
        switch token {
        case .butter: return butter
        case .blush: return blush
        case .mint: return mint
        case .sky: return sky
        case .lilac: return lilac
        case .peach: return peach
        }
    }

    static func pastelTint(for token: StickerColorToken) -> Color {
        color(for: token).opacity(0.45)
    }

    static func rounded(_ size: CGFloat, weight: Font.Weight = .bold) -> Font {
        .system(size: size, weight: weight, design: .rounded)
    }

    static func postcardSerif(_ size: CGFloat, weight: Font.Weight = .bold) -> Font {
        .system(size: size, weight: weight, design: .serif).italic()
    }
}

/// The app-wide neutral palette (matches the main Chat canvas). Use this for every screen.
struct NaiwaPalette {
    let isDark: Bool

    init(_ scheme: ColorScheme) { isDark = scheme == .dark }

    var canvas: Color { isDark ? .black : Color(hex: 0xF6F6F7) }
    var card: Color { isDark ? Color(hex: 0x1B1B1E) : .white }
    /// User messages wear the brand yellow in both modes: soft cream-yellow on the light canvas,
    /// a slightly muted Naiwa yellow on black so it doesn't glare.
    var userBubble: Color { isDark ? Color(hex: 0xF2C14E) : Color(hex: 0xFFF0B3) }
    /// Text on a user bubble — always dark, since the bubble is always yellow.
    var onUserBubble: Color { Color(hex: 0x1C1B1F) }
    var ink: Color { isDark ? Color(hex: 0xF4F4F6) : Color(hex: 0x1C1B1F) }
    var softInk: Color { isDark ? Color(hex: 0x8E8E93) : Color(hex: 0x716B7A) }
    var stroke: Color { isDark ? Color.white.opacity(0.06) : Color.black.opacity(0.06) }
    var dashed: Color { isDark ? Color.white.opacity(0.24) : Color.black.opacity(0.20) }
    /// Quiet neutral fill for icon wells, chips and secondary buttons.
    var subtleFill: Color { isDark ? Color.white.opacity(0.08) : Color.black.opacity(0.05) }
    /// Brand butter-yellow for "on" states (toggles, selection accents).
    var accent: Color { StickerTheme.naiwaYellow }
    /// Links in message text: at least 4.5:1 on the bubbles in both modes.
    var link: Color { isDark ? Color(hex: 0x6CB8FF) : Color(hex: 0x0A66C2) }
    /// Text/icon color on top of an `ink`-filled primary button.
    var onInk: Color { isDark ? .black : .white }
}

extension Color {
    init(hex: UInt32, alpha: Double = 1.0) {
        let r = Double((hex >> 16) & 0xFF) / 255.0
        let g = Double((hex >> 8) & 0xFF) / 255.0
        let b = Double(hex & 0xFF) / 255.0
        self.init(.sRGB, red: r, green: g, blue: b, opacity: alpha)
    }
}
