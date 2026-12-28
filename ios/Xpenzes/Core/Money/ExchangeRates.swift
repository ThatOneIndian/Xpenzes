import Foundation
import Supabase

/// "1 unit = X USD" for every supported currency.
struct RatesToUSD: Equatable, Sendable {
    private(set) var values: [Currency: Decimal]

    static let fallback = RatesToUSD(values: Dictionary(uniqueKeysWithValues: Currency.allCases.map { ($0, $0.fallbackRateToUSD) }))

    func rate(for currency: Currency) -> Decimal {
        if currency == .usd { return 1 }
        return values[currency] ?? currency.fallbackRateToUSD
    }

    mutating func set(_ rate: Decimal, for currency: Currency) {
        if rate > 0 { values[currency] = rate }
    }
}

/// Today's rates (specs/balances.md rule 5): live service, then the daily `fx_rates` table,
/// then built-in estimates.
struct ExchangeRateService: Sendable {
    var session: URLSession = .shared

    static let liveURL = URL(string: "https://open.er-api.com/v6/latest/USD")!

    func todaysRates() async -> RatesToUSD { await todaysRatesOrNil() ?? .fallback }

    /// nil when neither service could be read.
    func todaysRatesOrNil() async -> RatesToUSD? {
        if let live = try? await liveRates() { return live }
        return try? await savedRates()
    }

    private func liveRates() async throws -> RatesToUSD {
        var request = URLRequest(url: Self.liveURL)
        request.timeoutInterval = 8
        let (data, _) = try await session.data(for: request)
        return try Self.parseLive(data)
    }

    /// The service returns "units per 1 USD"; invert to "USD per unit".
    static func parseLive(_ data: Data) throws -> RatesToUSD {
        struct Response: Decodable {
            let result: String
            let rates: [String: Decimal]?
        }
        let response = try JSONDecoder().decode(Response.self, from: data)
        guard response.result == "success", let rates = response.rates else {
            throw URLError(.badServerResponse)
        }
        var result = RatesToUSD.fallback
        for currency in Currency.allCases {
            if let perUSD = rates[currency.code], perUSD > 0 {
                result.set(1 / perUSD, for: currency)
            }
        }
        return result
    }

    private func savedRates() async throws -> RatesToUSD {
        struct Row: Decodable {
            let currency: String
            let rate_to_usd: Decimal
        }
        let rows: [Row] = try await Backend.client.from("fx_rates")
            .select("currency, rate_to_usd").execute().value
        var result = RatesToUSD.fallback
        for row in rows {
            if let currency = Currency(rawValue: row.currency) { result.set(row.rate_to_usd, for: currency) }
        }
        return result
    }
}
