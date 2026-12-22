import Foundation
import SwiftUI
import Testing
import UIKit
@testable import Xpenzes

/// specs/appearance.md: the colors mirror tokens.json in both appearances, light text is readable,
/// and the choice is kept.
@MainActor
struct AppearanceTests {
    private struct RGBA: Equatable {
        var r, g, b, a: CGFloat

        /// Within half an 8-bit step, so rounding doesn't matter.
        func matches(_ o: RGBA) -> Bool {
            abs(r - o.r) < 0.002 && abs(g - o.g) < 0.002 && abs(b - o.b) < 0.002 && abs(a - o.a) < 0.002
        }

        func over(_ below: RGBA) -> RGBA {
            RGBA(r: r * a + below.r * (1 - a), g: g * a + below.g * (1 - a), b: b * a + below.b * (1 - a), a: 1)
        }

        var luminance: CGFloat {
            func linear(_ c: CGFloat) -> CGFloat { c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
            return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
        }

        func contrast(with o: RGBA) -> CGFloat {
            (max(luminance, o.luminance) + 0.05) / (min(luminance, o.luminance) + 0.05)
        }
    }

    private static let colors: [String: Color] = [
        "background": Theme.Colors.background, "surface": Theme.Colors.surface,
        "surfaceRaised": Theme.Colors.surfaceRaised, "accent": Theme.Colors.accent,
        "text": Theme.Colors.text, "textMuted": Theme.Colors.textMuted,
        "border": Theme.Colors.border, "fill": Theme.Colors.fill,
        "danger": Theme.Colors.danger, "success": Theme.Colors.success, "warning": Theme.Colors.warning,
    ]

    private static let categoryColors: [String: Color] = [
        "general": Theme.CategoryColors.general, "food": Theme.CategoryColors.food,
        "groceries": Theme.CategoryColors.groceries, "transport": Theme.CategoryColors.transport,
        "travel": Theme.CategoryColors.travel, "rent": Theme.CategoryColors.rent,
        "utilities": Theme.CategoryColors.utilities, "entertainment": Theme.CategoryColors.entertainment,
        "shopping": Theme.CategoryColors.shopping, "settlement": Theme.CategoryColors.settlement,
    ]

    private func resolve(_ color: Color, _ style: UIUserInterfaceStyle) -> RGBA {
        let ui = UIColor(color).resolvedColor(with: UITraitCollection(userInterfaceStyle: style))
        var c = RGBA(r: 0, g: 0, b: 0, a: 0)
        ui.getRed(&c.r, green: &c.g, blue: &c.b, alpha: &c.a)
        return c
    }

    private func parse(_ token: String) throws -> RGBA {
        if token.hasPrefix("#") {
            let hex = try #require(UInt32(token.dropFirst(), radix: 16))
            return RGBA(r: CGFloat((hex >> 16) & 0xFF) / 255, g: CGFloat((hex >> 8) & 0xFF) / 255, b: CGFloat(hex & 0xFF) / 255, a: 1)
        }
        let parts = token.dropFirst("rgba(".count).dropLast().split(separator: ",").compactMap { Double($0) }
        try #require(parts.count == 4)
        return RGBA(r: parts[0] / 255, g: parts[1] / 255, b: parts[2] / 255, a: parts[3])
    }

    @Test("colors mirror shared/design/tokens.json")
    func mirrorsTokens() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../shared/design/tokens.json").standardizedFileURL
        let tokens = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let sections: [(String, [String: Color], UIUserInterfaceStyle)] = [
            ("color", Self.colors, .dark), ("colorLight", Self.colors, .light),
            ("categoryColor", Self.categoryColors, .dark), ("categoryColorLight", Self.categoryColors, .light),
        ]
        for (section, colors, style) in sections {
            let expected = try #require(tokens[section] as? [String: String])
            #expect(Set(expected.keys) == Set(colors.keys), "\(section) names")
            for (name, token) in expected {
                let color = try #require(colors[name])
                #expect(try resolve(color, style).matches(parse(token)), "\(section).\(name)")
            }
        }
    }

    @Test("light text has at least 4.5:1 contrast")
    func lightContrast() {
        let background = resolve(Theme.Colors.background, .light)
        let surface = resolve(Theme.Colors.surface, .light)
        let tints: [String: CGFloat] = ["accent": 0.18, "warning": 0.15, "danger": 0.1, "success": 0.1]
        let text = Self.colors.filter { tints[$0.key] != nil || $0.key == "text" || $0.key == "textMuted" }
            .map { ($0.key, $0.value, tints[$0.key]) }
            + Self.categoryColors.map { ($0.key, $0.value, CGFloat(0.12)) }
        for (name, color, tint) in text {
            let c = resolve(color, .light)
            var behind = [background, surface]
            if let tint { behind.append(RGBA(r: c.r, g: c.g, b: c.b, a: tint).over(background)) }
            for b in behind {
                #expect(c.over(b).contrast(with: b) >= 4.5, "\(name)")
            }
        }
    }

    @Test("an unsent message is readable in light")
    func pendingMessageContrast() {
        let background = resolve(Theme.Colors.background, .light)
        let bubble = resolve(Theme.Colors.accentPending, .light).over(background)
        #expect(background.contrast(with: bubble) >= 4.5)
    }

    @Test("the choice is stored, and anything unknown follows the phone")
    func store() throws {
        let suite = "AppearanceTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = AppearanceStore(defaults: defaults)
        #expect(store.choice == .system)
        #expect(store.choice.interfaceStyle == .unspecified)
        for choice in [AppAppearance.dark, .light, .system] {
            store.select(choice)
            #expect(store.choice == choice)
            #expect(AppearanceStore(defaults: defaults).choice == choice)
        }
        defaults.set("sepia", forKey: "appearance")
        #expect(AppearanceStore(defaults: defaults).choice == .system)
    }

    @Test("the app isn't locked to one appearance")
    func notLocked() {
        #expect(Bundle.main.object(forInfoDictionaryKey: "UIUserInterfaceStyle") == nil)
    }
}
