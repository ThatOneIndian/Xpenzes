import Observation
import SwiftUI
import UIKit

/// Light, dark, or whatever the phone uses (specs/appearance.md).
enum AppAppearance: String, CaseIterable, Identifiable, Sendable {
    case system, light, dark

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .system: "System default"
        case .light: "Light"
        case .dark: "Dark"
        }
    }

    var interfaceStyle: UIUserInterfaceStyle {
        switch self {
        case .system: .unspecified
        case .light: .light
        case .dark: .dark
        }
    }
}

/// The appearance picked in Settings. Kept on this device only (rule 3).
@Observable @MainActor
final class AppearanceStore {
    static let shared = AppearanceStore()

    private(set) var choice: AppAppearance
    private let defaults: UserDefaults
    private static let key = "appearance"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        // Nothing stored, or a value this version doesn't know: follow the phone.
        choice = defaults.string(forKey: Self.key).flatMap(AppAppearance.init) ?? .system
    }

    func select(_ appearance: AppAppearance) {
        defaults.set(appearance.rawValue, forKey: Self.key)
        choice = appearance
    }
}

/// Sets the appearance on the whole window, so sheets, alerts, menus and the keyboard follow too.
/// `.preferredColorScheme` isn't used because an open sheet doesn't reliably follow it back to
/// the phone's setting when it becomes nil.
struct WindowAppearance: UIViewRepresentable {
    let style: UIUserInterfaceStyle

    func makeUIView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        return view
    }

    func updateUIView(_ view: ProbeView, context: Context) {
        view.style = style
    }

    final class ProbeView: UIView {
        var style: UIUserInterfaceStyle = .unspecified { didSet { apply() } }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            apply()
        }

        private func apply() {
            guard let window, window.overrideUserInterfaceStyle != style else { return }
            window.overrideUserInterfaceStyle = style
        }
    }
}
