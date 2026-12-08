import SwiftUI

/// Expense categories (legacy utils/categories.ts, shared/fixtures/categories.json).
struct ExpenseCategory: Identifiable, Equatable, Sendable {
    let id: String
    let systemImage: String
    let color: Color

    /// Categories a user can pick. `settlement` is internal (Settle Up payments).
    static let all: [ExpenseCategory] = [
        .init(id: "general", systemImage: "receipt", color: Theme.CategoryColors.general),
        .init(id: "food", systemImage: "fork.knife", color: Theme.CategoryColors.food),
        .init(id: "groceries", systemImage: "cart", color: Theme.CategoryColors.groceries),
        .init(id: "transport", systemImage: "car", color: Theme.CategoryColors.transport),
        .init(id: "travel", systemImage: "airplane", color: Theme.CategoryColors.travel),
        .init(id: "rent", systemImage: "house", color: Theme.CategoryColors.rent),
        .init(id: "utilities", systemImage: "bolt", color: Theme.CategoryColors.utilities),
        .init(id: "entertainment", systemImage: "film", color: Theme.CategoryColors.entertainment),
        .init(id: "shopping", systemImage: "bag", color: Theme.CategoryColors.shopping),
    ]

    static let settlement = ExpenseCategory(id: "settlement", systemImage: "banknote",
                                            color: Theme.CategoryColors.settlement)

    /// Shown name, in the current UI language (computed, so a language change applies at once).
    var label: String {
        switch id {
        case "food": String(localized: "Food & Drink", bundle: .ui)
        case "groceries": String(localized: "Groceries", bundle: .ui)
        case "transport": String(localized: "Transport", bundle: .ui)
        case "travel": String(localized: "Travel", bundle: .ui)
        case "rent": String(localized: "Rent", bundle: .ui)
        case "utilities": String(localized: "Utilities", bundle: .ui)
        case "entertainment": String(localized: "Fun", bundle: .ui)
        case "shopping": String(localized: "Shopping", bundle: .ui)
        case "settlement": String(localized: "Settlement", bundle: .ui)
        default: String(localized: "General", bundle: .ui)
        }
    }

    /// Unknown or missing ids fall back to General.
    static func of(_ id: String?) -> ExpenseCategory {
        if id == "settlement" { return settlement }
        return all.first { $0.id == id } ?? all[0]
    }

    /// Keyword guesses, checked in this order; first match wins.
    private static let keywords: [(String, String)] = [
        ("groceries", #"\b(grocer|supermarket|market|costco|walmart|target|trader joe|whole foods|aldi|kroger|safeway|lidl|tesco|sainsbury)"#),
        ("food", #"\b(restaurant|cafe|coffee|starbucks|pizza|sushi|ramen|izakaya|burger|bar|pub|grill|diner|bistro|kitchen|taco|bbq|bakery|dinner|lunch|breakfast|brunch|drinks|food|mcdonald|chipotle)"#),
        ("transport", #"\b(uber|lyft|taxi|cab|gas|fuel|shell|chevron|parking|toll|train|metro|subway|bus|transit)\b"#),
        ("travel", #"\b(hotel|airbnb|hostel|flight|airline|airport|booking|expedia|trip|vacation)\b"#),
        ("rent", #"\b(rent|lease|landlord|mortgage)\b"#),
        ("utilities", #"\b(electric|power|water|internet|wifi|utility|utilities|phone bill|gas bill|comcast|verizon|at&t)\b"#),
        ("entertainment", #"\b(movie|cinema|concert|ticket|netflix|spotify|game|bowling|karaoke|museum|show)\b"#),
        ("shopping", #"\b(amazon|mall|store|shop|clothing|ikea|best buy|apple store)\b"#),
    ]

    /// Category id guessed from a description or merchant name, or nil.
    static func guess(_ text: String?) -> String? {
        guard let text, !text.isEmpty else { return nil }
        return keywords.first { _, pattern in
            text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
        }?.0
    }
}
