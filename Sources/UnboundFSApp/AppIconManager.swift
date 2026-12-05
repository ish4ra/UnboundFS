// SPDX-License-Identifier: GPL-2.0-or-later

#if os(macOS)
import AppKit
import Foundation

/// Applies the user's chosen Light or Dark Shear app icon to both the running
/// `NSApplication` and the `.app` bundle in Finder / Applications / Launchpad
/// without breaking code signing (macOS `NSWorkspace.setIcon` writes the icon to
/// a top-level `Icon\r` extended-attribute resource fork excluded from bundle seals).
@MainActor
final class AppIconManager {
    enum ResolvedVariant: String {
        case light
        case dark
    }

    func resolveVariant(iconChoice: AppIconChoice, appearanceMode: AppAppearanceMode) -> ResolvedVariant {
        switch iconChoice {
        case .light:
            return .light
        case .dark:
            return .dark
        case .matchTheme:
            return appearanceMode.resolvesToDark ? .dark : .light
        }
    }

    /// Loads the official bundled 1024px Shear Light or Dark icon PNG for previews or application.
    static func loadBundledIcon(variant: ResolvedVariant) -> NSImage? {
        let resourceName = (variant == .dark) ? "AppIcon-dark" : "AppIcon-light"
        if let url = Bundle.main.url(forResource: resourceName, withExtension: "png"),
           let image = NSImage(contentsOf: url) {
            return image
        }
        return nil
    }

    /// Applies the resolved icon variant to `NSApp` and (when running from an `.app` bundle)
    /// updates the `.app` bundle icon cleanly on disk without invalidating `codesign`.
    @discardableResult
    func applyIcon(iconChoice: AppIconChoice, appearanceMode: AppAppearanceMode) -> ResolvedVariant {
        let variant = resolveVariant(iconChoice: iconChoice, appearanceMode: appearanceMode)
        let image = Self.loadBundledIcon(variant: variant)

        if let image, let app = NSApp {
            app.applicationIconImage = image
        }

        let bundlePath = Bundle.main.bundlePath
        guard bundlePath.hasSuffix(".app"),
              FileManager.default.isWritableFile(atPath: bundlePath) else {
            return variant
        }

        if variant == .light {
            // The sealed bundle's native `AppIcon.icns` is the official Light Shear icon,
            // so clearing the custom `Icon\r` override restores it cleanly with zero leftover files.
            NSWorkspace.shared.setIcon(nil, forFile: bundlePath, options: [])
        } else if let darkImage = image {
            // Resetting to nil first ensures Finder refreshes immediately on icon swaps.
            NSWorkspace.shared.setIcon(nil, forFile: bundlePath, options: [])
            NSWorkspace.shared.setIcon(darkImage, forFile: bundlePath, options: [])
        }

        NSWorkspace.shared.noteFileSystemChanged(bundlePath)
        return variant
    }
}
#endif
