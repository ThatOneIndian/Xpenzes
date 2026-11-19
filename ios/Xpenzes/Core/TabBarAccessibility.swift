import SwiftUI
import UIKit

/// SwiftUI does not reliably carry `.accessibilityIdentifier` onto tab-bar buttons (on `Tab` it is
/// dropped; on the tab's `Label` it shows up only on some launches), and it resets item identifiers
/// to the SF Symbol name when it rebuilds tab items. This sets the IDs on the
/// underlying `UITabBarItem`s instead, which is what UIKit exposes to XCUITest / XcodeBuildMCP.
///
/// Attach as `.background(TabBarAccessibilityIDs(ids:))` on the `TabView`. `ids` must be in tab order.
struct TabBarAccessibilityIDs: UIViewRepresentable {
    let ids: [String]

    func makeUIView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        return view
    }

    func updateUIView(_ view: ProbeView, context: Context) {
        view.ids = ids
        view.apply()
    }

    final class ProbeView: UIView {
        var ids: [String] = []
        private var timer: Timer?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            apply()
            // SwiftUI rebuilds tab items on some updates (e.g. badge changes) and resets their
            // identifiers to the SF Symbol name, without laying this view out again. Re-check
            // twice a second while on screen; it's four string comparisons.
            timer?.invalidate()
            timer = nil
            if window != nil {
                timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated { self?.apply() }
                }
            }
        }

        // No deinit needed: the timer is invalidated when the view leaves its window (above).

        override func layoutSubviews() {
            super.layoutSubviews()
            apply()
        }

        func apply() {
            guard let tabBarController = enclosingTabBarController() else { return }
            for (item, id) in zip(tabBarController.tabBar.items ?? [], ids)
            where item.accessibilityIdentifier != id {
                item.accessibilityIdentifier = id
            }
        }

        private func enclosingTabBarController() -> UITabBarController? {
            var responder: UIResponder? = self
            while let current = responder {
                if let controller = current as? UITabBarController { return controller }
                if let controller = current as? UIViewController, let tabs = controller.tabBarController {
                    return tabs
                }
                responder = current.next
            }
            return nil
        }
    }
}
