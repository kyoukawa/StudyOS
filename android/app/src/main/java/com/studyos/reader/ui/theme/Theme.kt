package com.studyos.reader.ui.theme

import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Typography
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.sp

/**
 * StudyOS v2.5 Cross-Platform Unified 60-30-10 Palette (aligned 1:1 with iPadOS StudyDesign).
 */
object StudyPalette {
    val Accent = Color(0xFF255480)          // Oxford Slate Blue (matches iPadOS Light)
    val AccentDark = Color(0xFF64A2DC)      // Glacier Sky Cobalt (matches iPadOS Dark)
    val HighlightAmber = Color(0xFFE5A93C)  // Highlight Behind Ink Amber
    val Ink = Color(0xFF16181D)
    val Charcoal = Color(0xFF15171B)        // Low-glare Dark Canvas (never #000000)
    val PaperBackground = Color(0xFFFAF9F5) // Warm Reading Paper
    val CanvasLight = Color(0xFFF3F4F7)
    val PureWhite = Color(0xFFFFFFFF)
    val SoftGray = Color(0xFFECEFF3)
    val SurfaceDark = Color(0xFF1D2026)
    val SurfaceVariantDark = Color(0xFF262A32)
    val HairlineLight = Color(0xFFE5E8EE)
    val HairlineDark = Color(0xFF2F343F)
    val MutedLight = Color(0xFF5A6270)
    val MutedDark = Color(0xFF9BA3B0)
}

private val LightColorScheme = lightColorScheme(
    primary = StudyPalette.Accent,
    onPrimary = Color.White,
    secondary = StudyPalette.Ink,
    onSecondary = Color.White,
    background = StudyPalette.CanvasLight,
    onBackground = StudyPalette.Ink,
    surface = StudyPalette.PureWhite,
    onSurface = StudyPalette.Ink,
    surfaceVariant = StudyPalette.SoftGray,
    onSurfaceVariant = StudyPalette.MutedLight,
    outline = StudyPalette.HairlineLight,
    outlineVariant = StudyPalette.HairlineLight
)

private val DarkColorScheme = darkColorScheme(
    primary = StudyPalette.AccentDark,
    onPrimary = StudyPalette.Charcoal,
    secondary = Color(0xFFE5E7EB),
    onSecondary = StudyPalette.Charcoal,
    background = StudyPalette.Charcoal,
    onBackground = Color(0xFFECEEF2),
    surface = StudyPalette.SurfaceDark,
    onSurface = Color(0xFFECEEF2),
    surfaceVariant = StudyPalette.SurfaceVariantDark,
    onSurfaceVariant = StudyPalette.MutedDark,
    outline = StudyPalette.HairlineDark,
    outlineVariant = StudyPalette.HairlineDark
)

private val MinimalTypography = Typography(
    headlineSmall = TextStyle(
        fontSize = 23.sp,
        fontWeight = FontWeight.SemiBold,
        letterSpacing = (-0.4).sp,
        lineHeight = 29.sp
    ),
    titleMedium = TextStyle(
        fontSize = 15.5.sp,
        fontWeight = FontWeight.SemiBold,
        lineHeight = 22.sp
    ),
    bodyMedium = TextStyle(
        fontSize = 14.sp,
        fontWeight = FontWeight.Normal,
        lineHeight = 20.sp
    ),
    bodySmall = TextStyle(
        fontSize = 12.sp,
        fontWeight = FontWeight.Normal,
        lineHeight = 16.sp
    ),
    labelMedium = TextStyle(
        fontSize = 12.sp,
        fontWeight = FontWeight.Medium,
        letterSpacing = 0.1.sp
    )
)

@Composable
fun StudyOSReaderTheme(
    darkTheme: Boolean = isSystemInDarkTheme(),
    content: @Composable () -> Unit
) {
    MaterialTheme(
        colorScheme = if (darkTheme) DarkColorScheme else LightColorScheme,
        typography = MinimalTypography,
        content = content
    )
}
