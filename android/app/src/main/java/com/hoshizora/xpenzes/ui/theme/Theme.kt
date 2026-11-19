package com.hoshizora.xpenzes.ui.theme

import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Shapes
import androidx.compose.material3.Typography
import androidx.compose.material3.darkColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.Font
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.hoshizora.xpenzes.R

/** Mirrors `shared/design/tokens.json`. Dark theme only. Change the tokens file first, then this. */
object XpenzesColors {
    val background = Color(0xFF0B0C1A)
    val surface = Color(0xFF12132A)
    val surfaceRaised = Color(0xFF161836)
    val accent = Color(0xFF7C9EF8)
    val text = Color(0xFFFFFFFF)
    val textMuted = Color.White.copy(alpha = 0.6f)
    val border = Color.White.copy(alpha = 0.15f)
    val fill = Color.White.copy(alpha = 0.08f)
    val danger = Color(0xFFFF3B30)
    val success = Color(0xFF34C759)
    val warning = Color(0xFFFF9500)
}

object CategoryColors {
    val general = Color(0xFF7C9EF8)
    val food = Color(0xFFFF9F0A)
    val groceries = Color(0xFF34C759)
    val transport = Color(0xFF5AC8FA)
    val travel = Color(0xFFBF5AF2)
    val rent = Color(0xFFFF6482)
    val utilities = Color(0xFFFFD60A)
    val entertainment = Color(0xFFFF453A)
    val shopping = Color(0xFF64D2FF)
    val settlement = Color(0xFF34C759)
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

private val ColorScheme = darkColorScheme(
    primary = XpenzesColors.accent,
    onPrimary = XpenzesColors.background,
    secondary = XpenzesColors.accent,
    background = XpenzesColors.background,
    onBackground = XpenzesColors.text,
    surface = XpenzesColors.surface,
    onSurface = XpenzesColors.text,
    surfaceVariant = XpenzesColors.surfaceRaised,
    onSurfaceVariant = XpenzesColors.textMuted,
    surfaceContainer = XpenzesColors.surface,
    outline = XpenzesColors.border,
    error = XpenzesColors.danger,
)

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
        colorScheme = ColorScheme,
        typography = AppTypography,
        shapes = AppShapes,
        content = content,
    )
}
