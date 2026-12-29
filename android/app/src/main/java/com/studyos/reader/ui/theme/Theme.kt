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
 * ReadOS × X iOS 极简圆角低饱和色板（60-30-10，克制强调蓝 #2563EB，WCAG AA 高对比度）。
 */
object StudyPalette {
    val Accent = Color(0xFF2563EB)
    val AccentDark = Color(0xFF60A5FA)
    val Ink = Color(0xFF141619)
    val Charcoal = Color(0xFF101215)
    val PaperBackground = Color(0xFFF6F5F0)
    val CanvasLight = Color(0xFFF5F6F8)
    val PureWhite = Color(0xFFFFFFFF)
    val SoftGray = Color(0xFFECEEF2)
    val SurfaceDark = Color(0xFF191C21)
    val SurfaceVariantDark = Color(0xFF23272E)
    val HairlineLight = Color(0xFFE2E6EC)
    val HairlineDark = Color(0xFF2A2F38)
    val MutedLight = Color(0xFF5D6673)
    val MutedDark = Color(0xFF9CA3AF)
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
