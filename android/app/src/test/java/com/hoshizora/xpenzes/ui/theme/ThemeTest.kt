package com.hoshizora.xpenzes.ui.theme

import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.compositeOver
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.graphics.toArgb
import com.hoshizora.xpenzes.core.AppAppearance
import com.hoshizora.xpenzes.core.money.ExpenseCategory
import java.io.File
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** specs/appearance.md: the palettes mirror tokens.json, and light text is readable. */
class ThemeTest {
    private val tokens: JsonObject = Json.parseToJsonElement(
        File(System.getProperty("fixtures.dir")!!).resolve("../design/tokens.json").readText(),
    ).jsonObject

    @After fun reset() { XpenzesColors.isDark = true }

    private fun Palette.named() = mapOf(
        "background" to background, "surface" to surface, "surfaceRaised" to surfaceRaised, "accent" to accent,
        "text" to text, "textMuted" to textMuted, "border" to border, "fill" to fill,
        "danger" to danger, "success" to success, "warning" to warning,
    )

    private fun CategoryPalette.named() = mapOf(
        "general" to general, "food" to food, "groceries" to groceries, "transport" to transport, "travel" to travel,
        "rent" to rent, "utilities" to utilities, "entertainment" to entertainment, "shopping" to shopping,
        "settlement" to settlement,
    )

    private fun parse(token: String): Color {
        if (token.startsWith("#")) return Color(0xFF000000 or token.drop(1).toLong(16))
        val (r, g, b, a) = token.removePrefix("rgba(").removeSuffix(")").split(",")
        return Color(r.toInt(), g.toInt(), b.toInt()).copy(alpha = a.toFloat())
    }

    private fun assertMirrors(section: String, colors: Map<String, Color>) {
        val expected = tokens.getValue(section).jsonObject.mapValues { parse(it.value.jsonPrimitive.content).toArgb() }
        assertEquals(section, expected, colors.mapValues { it.value.toArgb() })
    }

    @Test
    fun palettesMirrorTheTokensFile() {
        assertMirrors("color", DarkPalette.named())
        assertMirrors("colorLight", LightPalette.named())
        assertMirrors("categoryColor", DarkPalette.categories.named())
        assertMirrors("categoryColorLight", LightPalette.categories.named())
    }

    private fun contrast(a: Color, b: Color): Float {
        val (hi, lo) = listOf(a.luminance(), b.luminance()).sortedDescending()
        return (hi + 0.05f) / (lo + 0.05f)
    }

    @Test
    fun lightTextIsReadable() {
        val p = LightPalette
        val tints = mapOf("accent" to 0.18f, "warning" to 0.15f, "danger" to 0.10f, "success" to 0.10f)
        val textColors = p.named().filterKeys { it in tints || it == "text" || it == "textMuted" }
            .map { (name, color) -> Triple(name, color, tints[name]) } +
            p.categories.named().map { (name, color) -> Triple(name, color, 0.12f) }
        for ((name, color, tint) in textColors) {
            val behind = listOfNotNull(p.background, p.surface, tint?.let { color.copy(alpha = it).compositeOver(p.background) })
            for (b in behind) {
                val ratio = contrast(color.compositeOver(b), b)
                assertTrue("$name on $b is $ratio:1", ratio >= 4.5f)
            }
        }
    }

    @Test
    fun colorsFollowTheAppearance() {
        val food = ExpenseCategory.of("food")
        XpenzesColors.isDark = false
        assertEquals(LightPalette.background, XpenzesColors.background)
        assertEquals(LightPalette.categories.food, food.color)
        XpenzesColors.isDark = true
        assertEquals(DarkPalette.background, XpenzesColors.background)
        assertEquals(DarkPalette.categories.food, food.color)
    }

    @Test
    fun everyCategoryHasItsOwnColor() {
        val named = DarkPalette.categories.named()
        for (c in ExpenseCategory.ALL + ExpenseCategory.SETTLEMENT) assertEquals(c.id, named[c.id], c.color)
    }

    @Test
    fun unknownStoredChoiceFollowsThePhone() {
        assertEquals(AppAppearance.System, AppAppearance.of(null))
        assertEquals(AppAppearance.System, AppAppearance.of("sepia"))
        for (a in AppAppearance.entries) assertEquals(a, AppAppearance.of(a.key))
    }
}
