import Foundation
import Observation
import Supabase

/// Home currency and today's rates (specs/balances.md rules 4-6). Loaded after full sign-in.
@Observable @MainActor
final class PrefsStore {
    private(set) var homeCurrency: Currency = .usd
    private(set) var rates: RatesToUSD = .fallback
    private(set) var loadedFor: UUID?

    private let rateService: ExchangeRateService
    private let defaults: UserDefaults

    init(rateService: ExchangeRateService = ExchangeRateService(), defaults: UserDefaults = .standard) {
        self.rateService = rateService
        self.defaults = defaults
    }

    /// Rule 7: this account's last home currency and rates, shown until the new ones arrive.
    /// Another account starts from the defaults, never from the previous one's.
    func restore(userID: UUID) {
        let saved = SavedPrefs.read(from: defaults, userID: userID)
        homeCurrency = saved?.homeCurrency ?? .usd
        rates = saved?.ratesToUSD ?? .fallback
    }

    private func save(userID: UUID) {
        SavedPrefs(userID: userID, homeCurrency: homeCurrency, rates: rates).write(to: defaults)
    }

    func load(userID: UUID) async {
        struct Row: Decodable { let home_currency: String? }
        if loadedFor != userID { restore(userID: userID) }
        async let ratesTask = rateService.todaysRatesOrNil()
        let row: Row? = try? await Backend.client.from("profiles")
            .select("home_currency").eq("id", value: userID).single()
            .execute().value
        let fresh = await ratesTask
        guard !Task.isCancelled else { return } // signed out meanwhile
        // Currency and rates change together: a new currency at old rates shows wrong totals.
        // Unreadable (offline): keep the last known currency, and the last known rates.
        if let row { homeCurrency = Currency(code: row.home_currency) }
        if let fresh { rates = fresh }
        loadedFor = userID
        if row != nil { save(userID: userID) }
    }

    /// Optimistic; rolls back if the update fails or changes 0 rows (rule 6).
    func setHomeCurrency(_ currency: Currency, userID: UUID) async throws {
        let previous = homeCurrency
        homeCurrency = currency
        struct Update: Encodable { let home_currency: String }
        struct Row: Decodable { let home_currency: String }
        do {
            let rows: [Row] = try await Backend.client.from("profiles")
                .update(Update(home_currency: currency.code)).eq("id", value: userID)
                .select("home_currency").execute().value
            if rows.isEmpty { throw HomeCurrencyError.notSaved }
            save(userID: userID)
        } catch {
            homeCurrency = previous
            throw error
        }
    }

    /// Converts an amount (nil currency = USD) to the home currency at today's rate. Only for
    /// new amounts (e.g. pre-filling "Charged to card"); past expenses and debts use `converter`.
    func toHome(_ amount: Decimal, _ currency: Currency?) -> Decimal {
        Self.convert(amount, from: currency, to: homeCurrency, rates: rates)
    }

    /// Saved-rate conversion for past expenses and debts (specs/balances.md rule 4).
    var converter: HomeConverter { HomeConverter(home: homeCurrency, rates: rates) }

    nonisolated static func convert(_ amount: Decimal, from currency: Currency?, to home: Currency, rates: RatesToUSD) -> Decimal {
        let from = currency ?? .usd
        if from == home { return amount }
        let usd = amount * rates.rate(for: from)
        return usd / rates.rate(for: home)
    }
}

/// What `PrefsStore` remembers on this device. Rates are kept as text, never as Double.
struct SavedPrefs: Codable, Equatable {
    static let key = "prefs.last"
    let user: UUID
    let currency: String
    let rates: [String: String]

    init(userID: UUID, homeCurrency: Currency, rates: RatesToUSD) {
        user = userID
        currency = homeCurrency.code
        self.rates = Dictionary(uniqueKeysWithValues: rates.values.map { ($0.key.code, "\($0.value)") })
    }

    var homeCurrency: Currency { Currency(code: currency) }
    var ratesToUSD: RatesToUSD {
        Currency.allCases.reduce(into: .fallback) { result, currency in
            if let rate = Money.parse(rates[currency.code]) { result.set(rate, for: currency) }
        }
    }

    /// nil when nothing is saved for this account.
    static func read(from defaults: UserDefaults, userID: UUID) -> SavedPrefs? {
        guard let data = defaults.data(forKey: key),
              let saved = try? JSONDecoder().decode(SavedPrefs.self, from: data), saved.user == userID else { return nil }
        return saved
    }

    func write(to defaults: UserDefaults) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.key) }
    }
}

enum HomeCurrencyError: LocalizedError {
    case notSaved
    var errorDescription: String? { String(localized: "Your home currency could not be saved.", bundle: .ui) }
}

/// specs/balances.md rule 4: anything already recorded converts through its saved USD value;
/// today's rate is used only for USD -> home. Amounts already in the home currency are untouched.
struct HomeConverter: Sendable {
    let home: Currency
    let rates: RatesToUSD

    /// A past expense amount, with the rate saved on that expense (nil/0: built-in fallback).
    func value(_ amount: Decimal, _ currency: Currency, savedRateToUSD: Decimal?) -> Decimal {
        if currency == home { return amount }
        let usd = amount * Money.expenseRate(saved: savedRateToUSD, currency: currency.code)
        return fromUSD(usd)
    }

    /// An open debt: as is in the home currency, otherwise its `amount_usd` (saved rates).
    func value(_ debt: PairDebt) -> Decimal {
        if let currency = debt.currency, currency == home { return debt.amount }
        return fromUSD(debt.amountUSD)
    }

    func fromUSD(_ usd: Decimal) -> Decimal {
        home == .usd ? usd : usd / rates.rate(for: home)
    }
}
