import SwiftUI

/// Mirrors `shared/design/tokens.json`. Dark theme only. Change the tokens file first, then this.
enum Theme {
    enum Colors {
        static let background = Color(hex: 0x0B0C1A)
        static let surface = Color(hex: 0x12132A)
        static let surfaceRaised = Color(hex: 0x161836)
        static let accent = Color(hex: 0x7C9EF8)
        static let text = Color.white
        static let textMuted = Color.white.opacity(0.6)
        static let border = Color.white.opacity(0.15)
        static let fill = Color.white.opacity(0.08)
        static let danger = Color(hex: 0xFF3B30)
        static let success = Color(hex: 0x34C759)
        static let warning = Color(hex: 0xFF9500)
    }

    enum CategoryColors {
        static let general = Color(hex: 0x7C9EF8)
        static let food = Color(hex: 0xFF9F0A)
        static let groceries = Color(hex: 0x34C759)
        static let transport = Color(hex: 0x5AC8FA)
        static let travel = Color(hex: 0xBF5AF2)
        static let rent = Color(hex: 0xFF6482)
        static let utilities = Color(hex: 0xFFD60A)
        static let entertainment = Color(hex: 0xFF453A)
        static let shopping = Color(hex: 0x64D2FF)
        static let settlement = Color(hex: 0x34C759)
    }

    enum FontSize {
        static let caption: CGFloat = 12
        static let small: CGFloat = 13
        static let body: CGFloat = 15
        static let bodyLarge: CGFloat = 16
        static let title: CGFloat = 18
        static let heading: CGFloat = 24
        static let display: CGFloat = 36
    }

    enum Radius {
        static let sm: CGFloat = 8
        static let md: CGFloat = 12
        static let lg: CGFloat = 16
        static let xl: CGFloat = 20
        static let pill: CGFloat = 24
    }

    /// Outfit. PostScript names match the bundled files in Resources/Fonts.
    enum BodyWeight: String, CaseIterable {
        case light = "Outfit-Light"
        case regular = "Outfit-Regular"
        case medium = "Outfit-Medium"
        case semibold = "Outfit-SemiBold"
    }

    /// Cormorant Garamond.
    enum DisplayWeight: String, CaseIterable {
        case light = "CormorantGaramond-Light"
        case lightItalic = "CormorantGaramond-LightItalic"
        case regular = "CormorantGaramond-Regular"
        case semibold = "CormorantGaramond-SemiBold"
    }

    static func body(_ size: CGFloat = FontSize.body, _ weight: BodyWeight = .regular) -> Font {
        .custom(weight.rawValue, size: size)
    }

    static func display(_ size: CGFloat = FontSize.display, _ weight: DisplayWeight = .regular) -> Font {
        .custom(weight.rawValue, size: size)
    }

    /// Outfit has no italic and iOS doesn't synthesize one for custom fonts (`.italic()` does
    /// nothing), so slant it with a font matrix, like Android's synthetic italic.
    static func bodyOblique(_ size: CGFloat = FontSize.body, _ weight: BodyWeight = .regular) -> Font {
        guard let font = obliqueUIFont(size, weight) else { return body(size, weight) }
        return Font(font)
    }

    static func obliqueUIFont(_ size: CGFloat, _ weight: BodyWeight) -> UIFont? {
        guard let base = UIFont(name: weight.rawValue, size: size) else { return nil }
        let slant = CGAffineTransform(a: 1, b: 0, c: 0.21, d: 1, tx: 0, ty: 0) // about 12°
        return UIFont(descriptor: base.fontDescriptor.withMatrix(slant), size: size)
    }
}

extension ToolbarContent {
    /// Hides the iOS 26 Liquid Glass capsule behind a toolbar item (no-op before iOS 26).
    @ToolbarContentBuilder func withoutGlassBackground() -> some ToolbarContent {
        if #available(iOS 26.0, *) {
            sharedBackgroundVisibility(.hidden)
        } else {
            self
        }
    }
}

extension Color {
    /// `0xRRGGBB`, sRGB.
    init(hex: UInt32) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: 1
        )
    }
}
