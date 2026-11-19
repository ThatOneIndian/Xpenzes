package com.hoshizora.xpenzes.core.money

import androidx.compose.ui.graphics.Color
import com.hoshizora.xpenzes.ui.theme.CategoryColors

/** Expense categories (legacy utils/categories.ts, shared/fixtures/categories.json). */
data class ExpenseCategory(val id: String, val label: String, val emoji: String, val color: Color) {
    companion object {
        /** Categories a user can pick. `settlement` is internal (Settle Up payments). */
        val ALL = listOf(
            ExpenseCategory("general", "General", "🧾", CategoryColors.general),
            ExpenseCategory("food", "Food & Drink", "🍽️", CategoryColors.food),
            ExpenseCategory("groceries", "Groceries", "🛒", CategoryColors.groceries),
            ExpenseCategory("transport", "Transport", "🚗", CategoryColors.transport),
            ExpenseCategory("travel", "Travel", "✈️", CategoryColors.travel),
            ExpenseCategory("rent", "Rent", "🏠", CategoryColors.rent),
            ExpenseCategory("utilities", "Utilities", "⚡", CategoryColors.utilities),
            ExpenseCategory("entertainment", "Fun", "🎬", CategoryColors.entertainment),
            ExpenseCategory("shopping", "Shopping", "🛍️", CategoryColors.shopping),
        )

        val SETTLEMENT = ExpenseCategory("settlement", "Settlement", "💸", CategoryColors.settlement)

        /** Unknown or missing ids fall back to General. */
        fun of(id: String?): ExpenseCategory =
            if (id == "settlement") SETTLEMENT else ALL.firstOrNull { it.id == id } ?: ALL.first()

        /** Keyword guesses, checked in this order; first match wins. */
        private val KEYWORDS = listOf(
            "groceries" to "\\b(grocer|supermarket|market|costco|walmart|target|trader joe|whole foods|aldi|kroger|safeway|lidl|tesco|sainsbury)",
            "food" to "\\b(restaurant|cafe|coffee|starbucks|pizza|sushi|ramen|izakaya|burger|bar|pub|grill|diner|bistro|kitchen|taco|bbq|bakery|dinner|lunch|breakfast|brunch|drinks|food|mcdonald|chipotle)",
            "transport" to "\\b(uber|lyft|taxi|cab|gas|fuel|shell|chevron|parking|toll|train|metro|subway|bus|transit)\\b",
            "travel" to "\\b(hotel|airbnb|hostel|flight|airline|airport|booking|expedia|trip|vacation)\\b",
            "rent" to "\\b(rent|lease|landlord|mortgage)\\b",
            "utilities" to "\\b(electric|power|water|internet|wifi|utility|utilities|phone bill|gas bill|comcast|verizon|at&t)\\b",
            "entertainment" to "\\b(movie|cinema|concert|ticket|netflix|spotify|game|bowling|karaoke|museum|show)\\b",
            "shopping" to "\\b(amazon|mall|store|shop|clothing|ikea|best buy|apple store)\\b",
        ).map { (id, pattern) -> id to Regex(pattern, RegexOption.IGNORE_CASE) }

        fun guess(text: String?): String? {
            if (text.isNullOrEmpty()) return null
            return KEYWORDS.firstOrNull { (_, regex) -> regex.containsMatchIn(text) }?.first
        }
    }
}
