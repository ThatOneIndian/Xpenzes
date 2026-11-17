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

    init(rateService: ExchangeRateService = ExchangeRateService()) {
        self.rateService = rateService
    }

    func load(userID: UUID) async {
        struct Row: Decodable { let home_currency: String? }
        async let ratesTask = rateService.todaysRates()
        let row: Row? = try? await Backend.client.from("profiles")
            .select("home_currency").eq("id", value: userID).single()
            .execute().value
        homeCurrency = Currency(code: row?.home_currency)
        rates = await ratesTask
        loadedFor = userID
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
        } catch {
            homeCurrency = previous
            throw error
        }
    }

    /// Converts an amount (nil currency = USD) to the home currency at today's rate.
    func toHome(_ amount: Decimal, _ currency: Currency?) -> Decimal {
        Self.convert(amount, from: currency, to: homeCurrency, rates: rates)
    }

    nonisolated static func convert(_ amount: Decimal, from currency: Currency?, to home: Currency, rates: RatesToUSD) -> Decimal {
        let from = currency ?? .usd
        if from == home { return amount }
        let usd = amount * rates.rate(for: from)
        return usd / rates.rate(for: home)
    }
}

enum HomeCurrencyError: LocalizedError {
    case notSaved
    var errorDescription: String? { "Your home currency could not be saved." }
}
