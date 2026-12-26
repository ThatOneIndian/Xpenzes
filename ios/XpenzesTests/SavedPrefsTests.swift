import Foundation
import Testing
@testable import Xpenzes

/// specs/balances.md rule 7.
@Suite("Remembered home currency and rates")
@MainActor
struct SavedPrefsTests {
    private let defaults: UserDefaults
    private let alex = UUID(), blair = UUID()

    init() {
        let suite = "SavedPrefsTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
    }

    private var rates: RatesToUSD {
        var r = RatesToUSD.fallback
        r.set(Decimal(string: "0.00641234567890123456789")!, for: .jpy)
        return r
    }

    @Test func comesBackExactlyForTheSameAccount() {
        SavedPrefs(userID: alex, homeCurrency: .jpy, rates: rates).write(to: defaults)
        let store = PrefsStore(defaults: defaults)
        store.restore(userID: alex)
        #expect(store.homeCurrency == .jpy)
        #expect(store.rates == rates)
        #expect(store.loadedFor == nil) // still has to load
    }

    @Test func anotherAccountNeverGetsIt() {
        SavedPrefs(userID: alex, homeCurrency: .jpy, rates: rates).write(to: defaults)
        let store = PrefsStore(defaults: defaults)
        store.restore(userID: alex)
        store.restore(userID: blair)
        #expect(store.homeCurrency == .usd)
        #expect(store.rates == .fallback)
    }

    @Test func unreadableDataIsIgnored() {
        defaults.set(Data("nonsense".utf8), forKey: SavedPrefs.key)
        #expect(SavedPrefs.read(from: defaults, userID: alex) == nil)
    }
}
