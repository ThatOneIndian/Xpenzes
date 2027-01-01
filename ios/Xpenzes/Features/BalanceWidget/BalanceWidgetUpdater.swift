import BackgroundTasks
import Foundation
import Supabase
import UIKit
import WidgetKit

/// Keeps the home screen widget's snapshot current (specs/balance-widget.md rules 2-5). Only the
/// app talks to the server; the widget extension just draws what is saved here.
@MainActor
final class BalanceWidgetUpdater {
    static let shared = BalanceWidgetUpdater()

    /// Also listed in Info.plist (BGTaskSchedulerPermittedIdentifiers).
    nonisolated static let refreshTaskID = "com.hoshizora.xpenzes.app.balance-refresh"
    private nonisolated static let refreshInterval: TimeInterval = 60 * 60

    private let store: BalanceWidgetStore?
    private let fetch: @Sendable () async throws -> BalanceTotals
    private let reload: () -> Void
    /// Bumped on sign-out, so an update that was still loading can't bring the old totals back.
    private var generation = 0
    private var backgroundTask = UIBackgroundTaskIdentifier.invalid

    init(
        store: BalanceWidgetStore? = .shared,
        fetch: @escaping @Sendable () async throws -> BalanceTotals = { try await BalanceWidgetUpdater.fetchTotals() },
        reload: @escaping () -> Void = { WidgetCenter.shared.reloadTimelines(ofKind: BalanceWidgetStore.kind) }
    ) {
        self.store = store
        self.fetch = fetch
        self.reload = reload
    }

    func save(_ totals: BalanceTotals, at date: Date = .now) {
        store?.snapshot = BalanceSnapshot(totals: totals, updatedAt: date)
        reload()
    }

    /// Rule 5: signed out.
    func clear() {
        generation += 1
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.refreshTaskID)
        guard let store, store.snapshot != nil else { return }
        store.snapshot = nil
        reload()
    }

    /// Rule 7.
    func setLanguage(_ language: AppLanguage) {
        guard let store, store.language != language else { return }
        store.language = language
        reload()
    }

    /// Loads the totals and saves them. A failure keeps the last snapshot (rule 4).
    func refresh() async {
        let current = generation
        guard let totals = try? await fetch(), current == generation else { return }
        save(totals)
    }

    /// Rule 3.2: called when the app leaves the screen. Asks iOS for the time to finish the request.
    func appDidEnterBackground() async {
        Self.scheduleRefreshIfPlaced()
        endBackgroundTask()
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "balance-widget") { [weak self] in
            self?.endBackgroundTask()
        }
        await refresh()
        endBackgroundTask()
    }

    /// Rule 3.3: one background app refresh; asks for the next one first.
    func backgroundRefresh() async {
        Self.scheduleRefreshIfPlaced()
        await refresh()
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    /// Nonisolated: WidgetKit answers on its own queue.
    private nonisolated static func scheduleRefreshIfPlaced() {
        WidgetCenter.shared.getCurrentConfigurations { result in
            guard let widgets = try? result.get(), widgets.contains(where: { $0.kind == BalanceWidgetStore.kind }) else { return }
            let request = BGAppRefreshTaskRequest(identifier: refreshTaskID)
            request.earliestBeginDate = Date(timeIntervalSinceNow: refreshInterval)
            try? BGTaskScheduler.shared.submit(request) // refused on the simulator and when turned off
        }
    }

    /// Rule 1: the same totals as Home. Throws when signed out or when any part can't be loaded.
    nonisolated static func fetchTotals() async throws -> BalanceTotals {
        struct Row: Decodable, Sendable { let home_currency: String? }
        let userID = try await Backend.client.auth.session.user.id
        async let profile: Row = Backend.client.from("profiles")
            .select("home_currency").eq("id", value: userID).single()
            .execute().value
        async let debts = BalancesAPI.pairDebts()
        async let rates = ExchangeRateService().todaysRates()
        let home = Currency(code: try await profile.home_currency)
        let converter = HomeConverter(home: home, rates: await rates)
        let summary = BalanceSummary.summarize(try await debts, for: userID, home: home) { converter.value($0) }
        return BalanceTotals(owed: summary.owed, owe: summary.owe, currency: home)
    }
}
