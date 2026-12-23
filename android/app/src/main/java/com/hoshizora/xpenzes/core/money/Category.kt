package com.hoshizora.xpenzes.core.money

import androidx.compose.ui.graphics.Color
import com.hoshizora.xpenzes.ui.theme.CategoryColors
import com.hoshizora.xpenzes.R
import com.hoshizora.xpenzes.core.l10n.str

/** Expense categories (legacy utils/categories.ts, shared/fixtures/categories.json). */
data class ExpenseCategory(val id: String, val emoji: String) {
    /** Read on use so it follows the app language (specs/localization.md). */
    val label: String get() = when (id) {
        "food" -> str(R.string.food_and_drink)
        "groceries" -> str(R.string.groceries)
        "transport" -> str(R.string.transport)
        "travel" -> str(R.string.travel)
        "rent" -> str(R.string.rent)
        "utilities" -> str(R.string.utilities)
        "entertainment" -> str(R.string.fun_text)
        "shopping" -> str(R.string.shopping)
        "settlement" -> str(R.string.settlement)
        else -> str(R.string.general)
    }

    /** Read on use so it follows light / dark (specs/appearance.md). */
    val color: Color get() = when (id) {
        "food" -> CategoryColors.food
        "groceries" -> CategoryColors.groceries
        "transport" -> CategoryColors.transport
        "travel" -> CategoryColors.travel
        "rent" -> CategoryColors.rent
        "utilities" -> CategoryColors.utilities
        "entertainment" -> CategoryColors.entertainment
        "shopping" -> CategoryColors.shopping
        "settlement" -> CategoryColors.settlement
        else -> CategoryColors.general
    }

    companion object {
        /** Categories a user can pick. `settlement` is internal (Settle Up payments). */
        val ALL = listOf(
            ExpenseCategory("general", "🧾"),
            ExpenseCategory("food", "🍽️"),
            ExpenseCategory("groceries", "🛒"),
            ExpenseCategory("transport", "🚗"),
            ExpenseCategory("travel", "✈️"),
            ExpenseCategory("rent", "🏠"),
            ExpenseCategory("utilities", "⚡"),
            ExpenseCategory("entertainment", "🎬"),
            ExpenseCategory("shopping", "🛍️"),
        )

        val SETTLEMENT = ExpenseCategory("settlement", "💸")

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
