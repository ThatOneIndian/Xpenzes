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

        /// Last tab bar found by searching down from the window (see `tabBar()`).
        private weak var foundTabBar: UITabBar?

        func apply() {
            guard let tabBar = tabBar() else { return }
            var idsByTitle: [String: String] = [:]
            for (item, id) in zip(tabBar.items ?? [], ids) {
                if item.accessibilityIdentifier != id { item.accessibilityIdentifier = id }
                if let title = item.title { idsByTitle[title] = id }
            }
            // Some iOS versions (CI's 26.5 simulator) build the tab buttons without reading the
            // item's identifier, so also set it on each button view, matched by its label.
            Self.tagButtons(in: tabBar, idsByTitle: idsByTitle)
        }

        private static func tagButtons(in view: UIView, idsByTitle: [String: String]) {
            for subview in view.subviews {
                if subview.isAccessibilityElement, let label = subview.accessibilityLabel,
                   let id = idsByTitle[label], subview.accessibilityIdentifier != id {
                    subview.accessibilityIdentifier = id
                }
                tagButtons(in: subview, idsByTitle: idsByTitle)
            }
        }

        /// Walks up the responder chain first. On some simulators (CI's) this view is hosted outside
        /// the tab bar controller, so then search down from the window instead.
        private func tabBar() -> UITabBar? {
            if let tabBar = enclosingTabBarController()?.tabBar { return tabBar }
            if let tabBar = foundTabBar, tabBar.window != nil { return tabBar }
            foundTabBar = window.flatMap(Self.firstTabBar(in:))
            return foundTabBar
        }

        private static func firstTabBar(in view: UIView) -> UITabBar? {
            if let tabBar = view as? UITabBar { return tabBar }
            for subview in view.subviews {
                if let tabBar = firstTabBar(in: subview) { return tabBar }
            }
            return nil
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
