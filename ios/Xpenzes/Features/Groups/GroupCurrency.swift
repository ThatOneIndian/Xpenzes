import Foundation
import Supabase
import SwiftUI

/// Default currency per group (specs/group-currency.md).
enum GroupCurrency {
    /// Rule 4: a new expense starts in the draft's currency, else the group's default, else USD.
    static func starting(draftCurrency: String?, groupDefault: Currency?) -> Currency {
        if let draftCurrency { return Currency(code: draftCurrency) }
        return groupDefault ?? .usd
    }

    /// Rule 4.1: only a draft with a description or an amount counts; an empty one (left by
    /// tapping a field or changing the payer) doesn't hold the currency.
    static func draftCurrency(description: String, amount: String, currency: String) -> String? {
        description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && amount.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : currency
    }

    /// A stored code, or nil when it is missing or not a supported currency.
    static func parse(_ code: String?) -> Currency? {
        code.flatMap { Currency(rawValue: $0.uppercased()) }
    }

    /// Rule 7: best effort; nil when it can't be read (offline, or the column isn't there yet).
    static func load(groupID: UUID) async -> Currency? {
        struct Row: Decodable { let default_currency: String? }
        let row: Row? = try? await Backend.client.from("groups")
            .select("default_currency").eq("id", value: groupID).single().execute().value
        return parse(row?.default_currency)
    }
}

/// The "Default currency" row of Create group and Edit group (rules 2-3).
struct GroupCurrencyPicker: View {
    @Binding var currency: Currency

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Menu {
                ForEach(Currency.allCases) { c in
                    Button("\(c.symbol) \(c.code)") { currency = c }
                        .accessibilityIdentifier("group_currency_option_\(c.code)")
                }
            } label: {
                HStack {
                    Text("Default currency").foregroundStyle(Theme.Colors.text)
                    Spacer()
                    Text("\(currency.symbol) \(currency.code)").foregroundStyle(Theme.Colors.accent)
                }
                .font(Theme.body(Theme.FontSize.body, .medium))
                .padding(14)
                .background(Theme.Colors.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.md))
            }
            .accessibilityIdentifier("group_currency_picker")
            Text("New expenses in this group start in this currency.")
                .font(Theme.body(Theme.FontSize.small)).foregroundStyle(Theme.Colors.textMuted)
        }
    }
}
