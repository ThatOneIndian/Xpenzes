import Foundation
import Testing
@testable import Xpenzes

/// specs/balance-widget.md rules 2-6.
@MainActor
struct BalanceWidgetTests {
    private let totals = BalanceTotals(owed: Decimal(string: "1234.56")!, owe: Decimal(string: "0.1")!, currency: .eur)

    private func withStore(_ body: @MainActor (BalanceWidgetStore) async throws -> Void) async throws {
        let name = "BalanceWidgetTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        try await body(BalanceWidgetStore(defaults: defaults))
    }

    @Test func snapshotRoundTripsExactlyWithMoneyAsText() throws {
        let snapshot = BalanceSnapshot(totals: totals, updatedAt: Date(timeIntervalSince1970: 1_800_000_000))
        let data = try JSONEncoder().encode(snapshot)
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["owed"] as? String == "1234.56")
        #expect(json["owe"] as? String == "0.1")
        #expect(try JSONDecoder().decode(BalanceSnapshot.self, from: data) == snapshot)
    }

    @Test func unreadableDataCountsAsNoSnapshot() async throws {
        try await withStore { store in
            #expect(store.snapshot == nil)
            store.defaults.set(Data(#"{"owed":"x","owe":"1","currency":"USD","updatedAt":0}"#.utf8), forKey: "balance.snapshot")
            #expect(store.snapshot == nil)
        }
    }

    @Test func refreshSavesAndReloads() async throws {
        try await withStore { store in
            var reloads = 0
            let totals = totals
            let updater = BalanceWidgetUpdater(store: store, fetch: { totals }, reload: { reloads += 1 })
            await updater.refresh()
            #expect(store.snapshot?.totals == totals)
            #expect(reloads == 1)
        }
    }

    @Test func failedRefreshKeepsTheLastTotals() async throws {
        try await withStore { store in
            var reloads = 0
            let updater = BalanceWidgetUpdater(store: store, fetch: { throw URLError(.notConnectedToInternet) }, reload: { reloads += 1 })
            updater.save(totals)
            await updater.refresh()
            #expect(store.snapshot?.totals == totals)
            #expect(reloads == 1)
        }
    }

    @Test func signOutClearsAndDropsAnUpdateInFlight() async throws {
        try await withStore { store in
            let totals = totals
            let (started, startedSignal) = AsyncStream.makeStream(of: Void.self)
            let (finish, finishSignal) = AsyncStream.makeStream(of: Void.self)
            let updater = BalanceWidgetUpdater(store: store, fetch: {
                startedSignal.finish()
                for await _ in finish {}
                return totals
            }, reload: {})
            updater.save(totals)
            let refresh = Task { await updater.refresh() }
            for await _ in started {}
            updater.clear()
            finishSignal.finish()
            await refresh.value
            #expect(store.snapshot == nil)
        }
    }

    @Test func languageIsSavedOncePerChange() async throws {
        try await withStore { store in
            var reloads = 0
            let updater = BalanceWidgetUpdater(store: store, fetch: { throw URLError(.unknown) }, reload: { reloads += 1 })
            updater.setLanguage(.zhHant)
            updater.setLanguage(.zhHant)
            #expect(store.language == .zhHant)
            #expect(reloads == 1)
        }
    }

    @Test func updatedTextIsATimeTodayAndADateLater() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let saved = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 15, minute: 45)))
        let text = { (now: Date, locale: String) in
            BalanceUpdatedText.format(saved, now: now, locale: Locale(identifier: locale), calendar: calendar)
        }
        #expect(text(saved.addingTimeInterval(3600), "en").replacing("\u{202F}", with: " ") == "3:45 PM")
        #expect(text(saved.addingTimeInterval(3600), "ja") == "15:45")
        #expect(text(saved.addingTimeInterval(86_400), "en") == "Dec 8")
        #expect(text(saved.addingTimeInterval(86_400), "ja") == "12月8日")
    }
}
