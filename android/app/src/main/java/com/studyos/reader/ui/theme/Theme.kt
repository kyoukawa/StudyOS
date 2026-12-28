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
 * 极简黑白灰 + 纸感中性色板（无渐变、无冗余装饰、大留白）。
 */
object StudyPalette {
    val Ink = Color(0xFF141414)
    val Charcoal = Color(0xFF121212)
    val PaperBackground = Color(0xFFF6F4EE)
    val PureWhite = Color(0xFFFFFFFF)
    val SoftGray = Color(0xFFF2F2F2)
    val HairlineLight = Color(0xFFE5E5E5)
    val HairlineDark = Color(0xFF2B2B2B)
    val MutedLight = Color(0xFF6B6B6B)
    val MutedDark = Color(0xFF9E9E9E)
}

private val LightColorScheme = lightColorScheme(
    primary = StudyPalette.Ink,
    onPrimary = Color.White,
    secondary = Color(0xFF4A4A4A),
    onSecondary = Color.White,
    background = StudyPalette.PureWhite,
    onBackground = StudyPalette.Ink,
    surface = StudyPalette.PureWhite,
    onSurface = StudyPalette.Ink,
    surfaceVariant = StudyPalette.SoftGray,
    onSurfaceVariant = StudyPalette.MutedLight,
    outline = StudyPalette.HairlineLight,
    outlineVariant = StudyPalette.HairlineLight
)

private val DarkColorScheme = darkColorScheme(
    primary = Color(0xFFF0F0F0),
    onPrimary = StudyPalette.Charcoal,
    secondary = Color(0xFFBDBDBD),
    onSecondary = StudyPalette.Charcoal,
    background = StudyPalette.Charcoal,
    onBackground = Color(0xFFEBEBEB),
    surface = Color(0xFF1A1A1A),
    onSurface = Color(0xFFEBEBEB),
    surfaceVariant = Color(0xFF242424),
    onSurfaceVariant = StudyPalette.MutedDark,
    outline = StudyPalette.HairlineDark,
    outlineVariant = StudyPalette.HairlineDark
)

private val MinimalTypography = Typography(
    headlineSmall = TextStyle(
        fontSize = 22.sp,
        fontWeight = FontWeight.SemiBold,
        letterSpacing = (-0.3).sp,
        lineHeight = 28.sp
    ),
    titleMedium = TextStyle(
        fontSize = 16.sp,
        fontWeight = FontWeight.Medium,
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
        letterSpacing = 0.2.sp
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
