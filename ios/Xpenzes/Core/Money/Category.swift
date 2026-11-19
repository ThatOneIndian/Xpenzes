import SwiftUI

/// Expense categories (legacy utils/categories.ts, shared/fixtures/categories.json).
struct ExpenseCategory: Identifiable, Equatable, Sendable {
    let id: String
    let label: String
    let systemImage: String
    let color: Color

    /// Categories a user can pick. `settlement` is internal (Settle Up payments).
    static let all: [ExpenseCategory] = [
        .init(id: "general", label: "General", systemImage: "receipt", color: Theme.CategoryColors.general),
        .init(id: "food", label: "Food & Drink", systemImage: "fork.knife", color: Theme.CategoryColors.food),
        .init(id: "groceries", label: "Groceries", systemImage: "cart", color: Theme.CategoryColors.groceries),
        .init(id: "transport", label: "Transport", systemImage: "car", color: Theme.CategoryColors.transport),
        .init(id: "travel", label: "Travel", systemImage: "airplane", color: Theme.CategoryColors.travel),
        .init(id: "rent", label: "Rent", systemImage: "house", color: Theme.CategoryColors.rent),
        .init(id: "utilities", label: "Utilities", systemImage: "bolt", color: Theme.CategoryColors.utilities),
        .init(id: "entertainment", label: "Fun", systemImage: "film", color: Theme.CategoryColors.entertainment),
        .init(id: "shopping", label: "Shopping", systemImage: "bag", color: Theme.CategoryColors.shopping),
    ]

    static let settlement = ExpenseCategory(id: "settlement", label: "Settlement", systemImage: "banknote",
                                            color: Theme.CategoryColors.settlement)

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
