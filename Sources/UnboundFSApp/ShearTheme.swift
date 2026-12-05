// SPDX-License-Identifier: GPL-2.0-or-later

#if os(macOS)
import AppKit
import SwiftUI

/// User-selectable UI appearance for UnboundFS (default: dark-first Shear).
enum AppAppearanceMode: String, CaseIterable, Identifiable {
    case dark
    case light
    case system

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .dark: return "Dark"
        case .light: return "Light"
        case .system: return "System"
        }
    }

    var preferredColorScheme: ColorScheme? {
        switch self {
        case .dark: return .dark
        case .light: return .light
        case .system: return nil
        }
    }

    var nsAppearance: NSAppearance? {
        switch self {
        case .dark: return NSAppearance(named: .darkAqua)
        case .light: return NSAppearance(named: .aqua)
        case .system: return nil
        }
    }

    /// Resolves whether the effective appearance is currently dark (checking macOS system
    /// theme when `.system` is selected).
    var resolvesToDark: Bool {
        switch self {
        case .dark:
            return true
        case .light:
            return false
        case .system:
            let style = UserDefaults.standard.string(forKey: "AppleInterfaceStyle")
            return style?.caseInsensitiveCompare("Dark") == .orderedSame
        }
    }
}

/// User-selectable macOS app icon style (automatically linked to theme by default,
/// or explicitly pinned to Light / Dark Shear icon).
enum AppIconChoice: String, CaseIterable, Identifiable {
    case matchTheme
    case light
    case dark

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .matchTheme: return "Auto"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }
}

/// Adaptive **UnboundFS — Shear (Silver & Ember)** color tokens sourced from
/// `design/brand/palette/palette.json`. Automatically adapts cleanly across Dark & Light modes.
enum ShearTheme {
    private static func rgb(_ r: Int, _ g: Int, _ b: Int, alpha: CGFloat = 1.0) -> NSColor {
        NSColor(
            srgbRed: CGFloat(r) / 255.0,
            green: CGFloat(g) / 255.0,
            blue: CGFloat(b) / 255.0,
            alpha: alpha
        )
    }

    private static func adaptive(dark: NSColor, light: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let match = appearance.bestMatch(from: [.darkAqua, .aqua])
            return match == .darkAqua ? dark : light
        })
    }

    /// Window canvas background (`#121316` Ink in Dark; `#F2F4F7` soft Paper-Silver in Light),
    /// and high-contrast foreground on Ember accent buttons (`#121316` in Dark; `#FBFBFC` in Light).
    static let ink = adaptive(
        dark: rgb(0x12, 0x13, 0x16),
        light: rgb(0xF2, 0xF4, 0xF7)
    )

    /// Elevated control / secondary button fill (`#25282E` Graphite in Dark; `#E5E8EE` light Silver in Light).
    static let graphite = adaptive(
        dark: rgb(0x25, 0x28, 0x2E),
        light: rgb(0xE5, 0xE8, 0xEE)
    )

    /// Muted secondary text & captions (`#878D97` Steel in Dark; `#5B616C` accessible Steel in Light).
    static let steel = adaptive(
        dark: rgb(0x87, 0x8D, 0x97),
        light: rgb(0x5B, 0x61, 0x6C)
    )

    /// Body / subtitle text (`#D3D7DD` Silver in Dark; `#25282E` Graphite in Light).
    static let silver = adaptive(
        dark: rgb(0xD3, 0xD7, 0xDD),
        light: rgb(0x25, 0x28, 0x2E)
    )

    /// Primary headline text (`#FBFBFC` Paper in Dark; `#121316` Ink in Light).
    static let paper = adaptive(
        dark: rgb(0xFB, 0xFB, 0xFC),
        light: rgb(0x12, 0x13, 0x16)
    )

    /// `#FF5A2C` — Primary brand accent (Ember).
    static let ember = Color(nsColor: rgb(0xFF, 0x5A, 0x2C))

    /// Accent text highlight (`#FF6A3D` Reversed Ember on Dark; `#D44018` high-contrast Ember on Light).
    static let reversedEmber = adaptive(
        dark: rgb(0xFF, 0x6A, 0x3D),
        light: rgb(0xD4, 0x40, 0x18)
    )

    /// Hairline card border stroke.
    static let cardStroke = adaptive(
        dark: NSColor(white: 1.0, alpha: 0.08),
        light: rgb(0x12, 0x13, 0x16, alpha: 0.10)
    )

    /// Subtle control / secondary button hairline border stroke.
    static let controlStroke = adaptive(
        dark: NSColor(white: 1.0, alpha: 0.11),
        light: rgb(0x12, 0x13, 0x16, alpha: 0.13)
    )

    /// Elevated card surface (`#1B1D22` in Dark; `#FBFBFC` Paper in Light).
    static let surfaceElevated = adaptive(
        dark: rgb(0x1B, 0x1D, 0x22),
        light: rgb(0xFB, 0xFB, 0xFC)
    )

    /// Positive status emerald (`#34D399` on Dark; `#059669` high-contrast emerald on Light).
    static let statusGreen = adaptive(
        dark: rgb(0x34, 0xD3, 0x99),
        light: rgb(0x05, 0x96, 0x69)
    )

    /// Pure white toggle knob (always white in both Light & Dark modes).
    static let pureWhite = Color(nsColor: rgb(0xFB, 0xFB, 0xFC))
}

/// Custom macOS switch toggle styled strictly in the Shear (Silver & Ember) palette
/// so active switches glow Ember (`#FF5A2C`) instead of macOS System Blue.
struct ShearEmberToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .center, spacing: 10) {
            configuration.label
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button {
                withAnimation(.spring(response: 0.22, dampingFraction: 0.82)) {
                    configuration.isOn.toggle()
                }
            } label: {
                ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                    Capsule()
                        .fill(configuration.isOn ? ShearTheme.ember : ShearTheme.graphite)
                        .overlay(
                            Capsule()
                                .stroke(
                                    configuration.isOn
                                        ? ShearTheme.reversedEmber.opacity(0.65)
                                        : ShearTheme.controlStroke,
                                    lineWidth: 1
                                )
                        )
                        .frame(width: 34, height: 19)
                        .shadow(
                            color: configuration.isOn ? ShearTheme.ember.opacity(0.28) : .clear,
                            radius: 4,
                            y: 1
                        )

                    Circle()
                        .fill(ShearTheme.pureWhite)
                        .frame(width: 15, height: 15)
                        .padding(2)
                        .shadow(color: Color.black.opacity(0.28), radius: 1.5, y: 1)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .fixedSize()
            .accessibilityAddTraits(.isButton)
        }
    }
}
#endif
