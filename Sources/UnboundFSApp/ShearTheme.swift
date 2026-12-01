// SPDX-License-Identifier: GPL-2.0-or-later

#if os(macOS)
import SwiftUI

/// Exact approved **UnboundFS — Shear (Silver & Ember)** color tokens
/// sourced from `design/brand/palette/palette.json`.
enum ShearTheme {
    /// `#121316` — Darkest surface / primary dark background.
    static let ink = Color(red: 0x12 / 255.0, green: 0x13 / 255.0, blue: 0x16 / 255.0)
    /// `#25282E` — Elevated dark card surface / upper disc half.
    static let graphite = Color(red: 0x25 / 255.0, green: 0x28 / 255.0, blue: 0x2E / 255.0)
    /// `#878D97` — Secondary text and icons / lower disc half.
    static let steel = Color(red: 0x87 / 255.0, green: 0x8D / 255.0, blue: 0x97 / 255.0)
    /// `#D3D7DD` — Neutral light border / silver surface.
    static let silver = Color(red: 0xD3 / 255.0, green: 0xD7 / 255.0, blue: 0xDD / 255.0)
    /// `#FBFBFC` — Primary light text on dark surfaces / paper surface.
    static let paper = Color(red: 0xFB / 255.0, green: 0xFB / 255.0, blue: 0xFC / 255.0)
    /// `#FF5A2C` — Primary brand accent (Ember).
    static let ember = Color(red: 0xFF / 255.0, green: 0x5A / 255.0, blue: 0x2C / 255.0)
    /// `#FF6A3D` — Reversed Ember tint for dark-background highlights.
    static let reversedEmber = Color(red: 0xFF / 255.0, green: 0x6A / 255.0, blue: 0x3D / 255.0)

    /// Subtle dark card stroke.
    static let cardStroke = Color.white.opacity(0.08)
    /// Subtle elevated container fill.
    static let surfaceElevated = Color(red: 0x1B / 255.0, green: 0x1D / 255.0, blue: 0x22 / 255.0)
}
#endif
