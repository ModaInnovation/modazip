import AppKit
import SwiftUI

enum QuickLookTheme {
    private static let highContrastAppearances: [NSAppearance.Name] = [
        .accessibilityHighContrastDarkAqua,
        .accessibilityHighContrastVibrantDark,
        .accessibilityHighContrastAqua,
        .accessibilityHighContrastVibrantLight,
    ]

    private static func srgb(_ hex: UInt32, alpha: CGFloat = 1) -> NSColor {
        let r = CGFloat((hex >> 16) & 0xFF) / 255
        let g = CGFloat((hex >> 8) & 0xFF) / 255
        let b = CGFloat(hex & 0xFF) / 255
        return NSColor(srgbRed: r, green: g, blue: b, alpha: alpha)
    }

    private static func dynamicColor(
        name: String,
        light: NSColor,
        dark: NSColor,
        lightHighContrast: NSColor? = nil,
        darkHighContrast: NSColor? = nil
    ) -> Color {
        Color(
            nsColor: NSColor(name: name) { appearance in
                let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    || appearance.name.rawValue.localizedCaseInsensitiveContains("Dark")
                let isHighContrast = highContrastAppearances.contains(appearance.name)
                    || appearance.name.rawValue.localizedCaseInsensitiveContains("Accessibility")
                    || appearance.name.rawValue.localizedCaseInsensitiveContains("HighContrast")
                    || NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
                switch (isDark, isHighContrast) {
                case (false, false): return light
                case (true, false): return dark
                case (false, true): return lightHighContrast ?? light
                case (true, true): return darkHighContrast ?? dark
                }
            }
        )
    }

    static let accent = dynamicColor(
        name: "ModaZipQL.accent",
        light: srgb(0x515ADD),
        dark: srgb(0x949EFF),
        lightHighContrast: srgb(0x3B44C9),
        darkHighContrast: srgb(0xB8C0FF)
    )

    static let accentText = dynamicColor(
        name: "ModaZipQL.accentText",
        light: srgb(0x434CD1),
        dark: srgb(0xB6BDFF),
        lightHighContrast: srgb(0x3038B5),
        darkHighContrast: srgb(0xD8DCFF)
    )

    static let accentSubtle = dynamicColor(
        name: "ModaZipQL.accentSubtle",
        light: srgb(0x515ADD, alpha: 0.12),
        dark: srgb(0x6E78FF, alpha: 0.24),
        lightHighContrast: srgb(0x3B44C9, alpha: 0.20),
        darkHighContrast: srgb(0x8E97FF, alpha: 0.34)
    )

    static let canvas = dynamicColor(
        name: "ModaZipQL.canvas",
        light: srgb(0xF6F7FA),
        dark: srgb(0x1C1D22),
        lightHighContrast: srgb(0xF0F2F7),
        darkHighContrast: srgb(0x14151A)
    )

    static let card = dynamicColor(
        name: "ModaZipQL.card",
        light: srgb(0xFFFFFF),
        dark: srgb(0x25272E),
        lightHighContrast: srgb(0xFFFFFF),
        darkHighContrast: srgb(0x1E2027)
    )

    static let well = dynamicColor(
        name: "ModaZipQL.well",
        light: srgb(0x2B3470, alpha: 0.06),
        dark: NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.06),
        lightHighContrast: NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.09),
        darkHighContrast: NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.12)
    )

    static let textPrimary = dynamicColor(
        name: "ModaZipQL.textPrimary",
        light: srgb(0x252939),
        dark: srgb(0xF2F4F8),
        lightHighContrast: srgb(0x10131C),
        darkHighContrast: srgb(0xFFFFFF)
    )

    static let textSecondary = dynamicColor(
        name: "ModaZipQL.textSecondary",
        light: srgb(0x5C616E),
        dark: srgb(0x9BA1AE),
        lightHighContrast: srgb(0x373C47),
        darkHighContrast: srgb(0xC6CCD8)
    )

    static let textTertiary = dynamicColor(
        name: "ModaZipQL.textTertiary",
        light: srgb(0x6B7180),
        dark: srgb(0x8B91A0),
        lightHighContrast: srgb(0x505666),
        darkHighContrast: srgb(0xB2B8C6)
    )

    static let separator = dynamicColor(
        name: "ModaZipQL.separator",
        light: NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.08),
        dark: NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.11),
        lightHighContrast: NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.24),
        darkHighContrast: NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.24)
    )

    static let warning = dynamicColor(
        name: "ModaZipQL.warning",
        light: srgb(0xB25C0A),
        dark: srgb(0xF5A623),
        lightHighContrast: srgb(0x8A4300),
        darkHighContrast: srgb(0xFFC14D)
    )

    static let danger = dynamicColor(
        name: "ModaZipQL.danger",
        light: srgb(0xC73333),
        dark: srgb(0xFF6B6B),
        lightHighContrast: srgb(0xA11A1A),
        darkHighContrast: srgb(0xFF8C8C)
    )
}
