import SwiftUI

/// Mirrors `shared/design/tokens.json`. Change the tokens file first, then this. Every color is
/// dynamic: it follows the light / dark appearance on screen (specs/appearance.md). `background`
/// doubles as the text color on accent and category fills, in both appearances.
enum Theme {
    enum Colors {
        static let background = Color(light: 0xF1F3FA, dark: 0x0B0C1A)
        static let surface = Color(light: 0xFFFFFF, dark: 0x12132A)
        static let surfaceRaised = Color(light: 0xF1F3FA, dark: 0x161836)
        static let accent = Color(light: 0x3053C6, dark: 0x7C9EF8)
        static let text = Color(light: 0x12132A, dark: 0xFFFFFF)
        static let textMuted = Color(light: 0x12132A, dark: 0xFFFFFF, lightOpacity: 0.66, darkOpacity: 0.6)
        static let border = Color(light: 0x12132A, dark: 0xFFFFFF, lightOpacity: 0.15, darkOpacity: 0.15)
        static let fill = Color(light: 0x12132A, dark: 0xFFFFFF, lightOpacity: 0.06, darkOpacity: 0.08)
        /// Accent for a message not sent yet. Less faded in light, where the text on it is pale.
        static let accentPending = Color(light: 0x3053C6, dark: 0x7C9EF8, lightOpacity: 0.9, darkOpacity: 0.6)
        static let danger = Color(light: 0xC0281C, dark: 0xFF3B30)
        static let success = Color(light: 0x187332, dark: 0x34C759)
        static let warning = Color(light: 0x944E05, dark: 0xFF9500)
    }

    enum CategoryColors {
        static let general = Color(light: 0x3053C6, dark: 0x7C9EF8)
        static let food = Color(light: 0x985000, dark: 0xFF9F0A)
        static let groceries = Color(light: 0x187131, dark: 0x34C759)
        static let transport = Color(light: 0x086A93, dark: 0x5AC8FA)
        static let travel = Color(light: 0x9130C9, dark: 0xBF5AF2)
        static let rent = Color(light: 0xB72558, dark: 0xFF6482)
        static let utilities = Color(light: 0x7D5E00, dark: 0xFFD60A)
        static let entertainment = Color(light: 0xBB271C, dark: 0xFF453A)
        static let shopping = Color(light: 0x096B8D, dark: 0x64D2FF)
        static let settlement = Color(light: 0x187131, dark: 0x34C759)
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
    /// A color that follows the appearance it is drawn in. `0xRRGGBB`, sRGB.
    init(light: UInt32, dark: UInt32, lightOpacity: CGFloat = 1, darkOpacity: CGFloat = 1) {
        self.init(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .light
                ? UIColor(hex: light, alpha: lightOpacity)
                : UIColor(hex: dark, alpha: darkOpacity)
        })
    }

    /// `0xRRGGBB`, sRGB. The same in both appearances.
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

extension UIColor {
    /// `0xRRGGBB`, sRGB.
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(
            red: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: alpha
        )
    }
}
