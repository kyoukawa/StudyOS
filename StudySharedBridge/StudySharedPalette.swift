import SwiftUI

/// StudyOS v2.5 Single-Source-of-Truth 60-30-10 Design Tokens
/// Shared across iPadOS/iOS Main App, WidgetKit Extensions, and ActivityKit Dynamic Island.
public enum StudySharedPalette {
    // 10% Academic Accent (Oxford Slate #255480 / Glacier Cobalt #64A2DC)
    public static let accentLight = Color(red: 0x25 / 255.0, green: 0x54 / 255.0, blue: 0x80 / 255.0)
    public static let accentDark  = Color(red: 0x64 / 255.0, green: 0xA2 / 255.0, blue: 0xDC / 255.0)

    // Highlight Behind Ink Amber Accent (#E5A93C / #F0B449)
    public static let highlightAmber = Color(red: 0xE5 / 255.0, green: 0xA9 / 255.0, blue: 0x3C / 255.0)

    // 60% Low-Glare Reading Canvas (#FAF9F5 / #15171B — never pure #FFFFFF or #000000)
    public static let paperLight = Color(red: 0xFA / 255.0, green: 0xF9 / 255.0, blue: 0xF5 / 255.0)
    public static let paperDark  = Color(red: 0x15 / 255.0, green: 0x17 / 255.0, blue: 0x1B / 255.0)

    // 30% Elevated Chrome & Card Surfaces (#FFFFFF / #1D2026)
    public static let elevatedLight = Color.white
    public static let elevatedDark  = Color(red: 0x1D / 255.0, green: 0x20 / 255.0, blue: 0x26 / 255.0)

    // Semantic Status Colors (WCAG AA compliant in both schemes)
    public static let successLight = Color(red: 0x1F / 255.0, green: 0x6F / 255.0, blue: 0x4A / 255.0)
    public static let successDark  = Color(red: 0x47 / 255.0, green: 0xB8 / 255.0, blue: 0x81 / 255.0)
    public static let warningLight = Color(red: 0x9A / 255.0, green: 0x5B / 255.0, blue: 0x13 / 255.0)
    public static let warningDark  = Color(red: 0xE5 / 255.0, green: 0x9A / 255.0, blue: 0x3C / 255.0)
    public static let dangerLight  = Color(red: 0xB4 / 255.0, green: 0x23 / 255.0, blue: 0x18 / 255.0)
    public static let dangerDark   = Color(red: 0xF0 / 255.0, green: 0x65 / 255.0, blue: 0x5B / 255.0)

    public static func accent(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? accentDark : accentLight
    }

    public static func paperSurface(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? paperDark : paperLight
    }

    public static func elevatedSurface(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? elevatedDark : elevatedLight
    }

    public static func mutedFill(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.075) : Color.black.opacity(0.045)
    }

    public static func hairline(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.12) : Color.black.opacity(0.09)
    }

    public static func success(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? successDark : successLight
    }

    public static func warning(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? warningDark : warningLight
    }

    public static func danger(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? dangerDark : dangerLight
    }
}
