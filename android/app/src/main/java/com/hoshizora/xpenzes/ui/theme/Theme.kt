package com.hoshizora.xpenzes.ui.theme

import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Shapes
import androidx.compose.material3.Typography
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.Font
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.hoshizora.xpenzes.R

/** One appearance's colors. Names match `shared/design/tokens.json`. */
class Palette(
    val background: Color,
    val surface: Color,
    val surfaceRaised: Color,
    val accent: Color,
    val text: Color,
    val textMuted: Color,
    val border: Color,
    val fill: Color,
    val danger: Color,
    val success: Color,
    val warning: Color,
    val categories: CategoryPalette,
)

class CategoryPalette(
    val general: Color,
    val food: Color,
    val groceries: Color,
    val transport: Color,
    val travel: Color,
    val rent: Color,
    val utilities: Color,
    val entertainment: Color,
    val shopping: Color,
    val settlement: Color,
)

val DarkPalette = Palette(
    background = Color(0xFF0B0C1A),
    surface = Color(0xFF12132A),
    surfaceRaised = Color(0xFF161836),
    accent = Color(0xFF7C9EF8),
    text = Color(0xFFFFFFFF),
    textMuted = Color(0xFFFFFFFF).copy(alpha = 0.6f),
    border = Color(0xFFFFFFFF).copy(alpha = 0.15f),
    fill = Color(0xFFFFFFFF).copy(alpha = 0.08f),
    danger = Color(0xFFFF3B30),
    success = Color(0xFF34C759),
    warning = Color(0xFFFF9500),
    categories = CategoryPalette(
        general = Color(0xFF7C9EF8),
        food = Color(0xFFFF9F0A),
        groceries = Color(0xFF34C759),
        transport = Color(0xFF5AC8FA),
        travel = Color(0xFFBF5AF2),
        rent = Color(0xFFFF6482),
        utilities = Color(0xFFFFD60A),
        entertainment = Color(0xFFFF453A),
        shopping = Color(0xFF64D2FF),
        settlement = Color(0xFF34C759),
    ),
)

val LightPalette = Palette(
    background = Color(0xFFF1F3FA),
    surface = Color(0xFFFFFFFF),
    surfaceRaised = Color(0xFFF1F3FA),
    accent = Color(0xFF3053C6),
    text = Color(0xFF12132A),
    textMuted = Color(0xFF12132A).copy(alpha = 0.66f),
    border = Color(0xFF12132A).copy(alpha = 0.15f),
    fill = Color(0xFF12132A).copy(alpha = 0.06f),
    danger = Color(0xFFC0281C),
    success = Color(0xFF187332),
    warning = Color(0xFF944E05),
    categories = CategoryPalette(
        general = Color(0xFF3053C6),
        food = Color(0xFF985000),
        groceries = Color(0xFF187131),
        transport = Color(0xFF086A93),
        travel = Color(0xFF9130C9),
        rent = Color(0xFFB72558),
        utilities = Color(0xFF7D5E00),
        entertainment = Color(0xFFBB271C),
        shopping = Color(0xFF096B8D),
        settlement = Color(0xFF187131),
    ),
)

/**
 * The colors of the appearance on screen (specs/appearance.md). Mirrors `shared/design/tokens.json`;
 * change the tokens file first, then the palettes above. Read colors where they are drawn; never
 * keep one in a top-level `val`, it would stay in the old appearance. `background` doubles as the
 * text color on accent and category fills, in both appearances.
 */
object XpenzesColors {
    /** Set by MainActivity, which is recreated when the appearance changes. */
    var isDark by mutableStateOf(true)
    val palette: Palette get() = if (isDark) DarkPalette else LightPalette

    val background: Color get() = palette.background
    val surface: Color get() = palette.surface
    val surfaceRaised: Color get() = palette.surfaceRaised
    val accent: Color get() = palette.accent
    val text: Color get() = palette.text
    val textMuted: Color get() = palette.textMuted
    val border: Color get() = palette.border
    val fill: Color get() = palette.fill
    val danger: Color get() = palette.danger
    val success: Color get() = palette.success
    val warning: Color get() = palette.warning
}

object CategoryColors {
    val general: Color get() = XpenzesColors.palette.categories.general
    val food: Color get() = XpenzesColors.palette.categories.food
    val groceries: Color get() = XpenzesColors.palette.categories.groceries
    val transport: Color get() = XpenzesColors.palette.categories.transport
    val travel: Color get() = XpenzesColors.palette.categories.travel
    val rent: Color get() = XpenzesColors.palette.categories.rent
    val utilities: Color get() = XpenzesColors.palette.categories.utilities
    val entertainment: Color get() = XpenzesColors.palette.categories.entertainment
    val shopping: Color get() = XpenzesColors.palette.categories.shopping
    val settlement: Color get() = XpenzesColors.palette.categories.settlement
}

object FontSizes {
    val caption = 12.sp
    val small = 13.sp
    val body = 15.sp
    val bodyLarge = 16.sp
    val title = 18.sp
    val heading = 24.sp
    val display = 36.sp
}

object Radii {
    val sm = 8.dp
    val md = 12.dp
    val lg = 16.dp
    val xl = 20.dp
    val pill = 24.dp
}

/** Outfit: body text. */
val BodyFont = FontFamily(
    Font(R.font.outfit_light, FontWeight.Light),
    Font(R.font.outfit_regular, FontWeight.Normal),
    Font(R.font.outfit_medium, FontWeight.Medium),
    Font(R.font.outfit_semibold, FontWeight.SemiBold),
)

/** Cormorant Garamond: display text. */
val DisplayFont = FontFamily(
    Font(R.font.cormorant_garamond_light, FontWeight.Light),
    Font(R.font.cormorant_garamond_light_italic, FontWeight.Light, FontStyle.Italic),
    Font(R.font.cormorant_garamond_regular, FontWeight.Normal),
    Font(R.font.cormorant_garamond_semibold, FontWeight.SemiBold),
)

private val DarkScheme = with(DarkPalette) {
    darkColorScheme(
        primary = accent,
        onPrimary = background,
        secondary = accent,
        background = background,
        onBackground = text,
        surface = surface,
        onSurface = text,
        surfaceVariant = surfaceRaised,
        onSurfaceVariant = textMuted,
        surfaceContainer = surface,
        outline = border,
        error = danger,
    )
}

/** Also sets the containers Material would otherwise tint lavender (dialogs, menus, tab pill). */
private val LightScheme = with(LightPalette) {
    lightColorScheme(
        primary = accent,
        onPrimary = background,
        secondary = accent,
        secondaryContainer = Color(0xFFDCE3F8),
        onSecondaryContainer = text,
        background = background,
        onBackground = text,
        surface = surface,
        onSurface = text,
        surfaceVariant = surfaceRaised,
        onSurfaceVariant = textMuted,
        surfaceContainerLowest = surface,
        surfaceContainerLow = surface,
        surfaceContainer = surface,
        surfaceContainerHigh = surface,
        surfaceContainerHighest = Color(0xFFE4E6F0),
        outline = border,
        error = danger,
    )
}

private fun body(size: androidx.compose.ui.unit.TextUnit, weight: FontWeight = FontWeight.Normal) =
    TextStyle(fontFamily = BodyFont, fontWeight = weight, fontSize = size)

private fun display(size: androidx.compose.ui.unit.TextUnit, weight: FontWeight = FontWeight.Normal) =
    TextStyle(fontFamily = DisplayFont, fontWeight = weight, fontSize = size)

private val AppTypography = Typography(
    displayMedium = display(FontSizes.display, FontWeight.SemiBold),
    headlineMedium = display(FontSizes.heading, FontWeight.SemiBold),
    titleMedium = body(FontSizes.title, FontWeight.Medium),
    bodyLarge = body(FontSizes.bodyLarge),
    bodyMedium = body(FontSizes.body),
    bodySmall = body(FontSizes.small),
    labelLarge = body(FontSizes.body, FontWeight.Medium),
    labelMedium = body(FontSizes.caption, FontWeight.Medium),
    labelSmall = body(FontSizes.caption),
)

private val AppShapes = Shapes(
    extraSmall = RoundedCornerShape(Radii.sm),
    small = RoundedCornerShape(Radii.sm),
    medium = RoundedCornerShape(Radii.md),
    large = RoundedCornerShape(Radii.lg),
    extraLarge = RoundedCornerShape(Radii.xl),
)

@Composable
fun XpenzesTheme(content: @Composable () -> Unit) {
    MaterialTheme(
        colorScheme = if (XpenzesColors.isDark) DarkScheme else LightScheme,
        typography = AppTypography,
        shapes = AppShapes,
        content = content,
    )
}
