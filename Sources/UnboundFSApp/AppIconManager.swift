// SPDX-License-Identifier: GPL-2.0-or-later

#if os(macOS)
import AppKit
import Foundation

/// Resolves and applies the user's unified Light or Dark Shear app icon cleanly without
/// adding resource-fork / FinderInfo detritus (which macOS `codesign --strict` forbids).
///
/// - Switching between Dark and Light updates both the entire UnboundFS UI and the running
///   `NSApplication` icon instantaneously.
/// - When Persistent App Identity is active, the `.app` bundle icon in Finder / Applications /
///   Launchpad updates cleanly via `CFBundleIconFile` (`AppIcon` vs `AppIcon-dark`) + atomic
///   re-signing (keeping `codesign --verify --deep --strict` 100% valid and Full Disk Access
///   intact with a byte-identical Designated Requirement).
@MainActor
final class AppIconManager {
    enum ResolvedVariant: String, Sendable {
        case light
        case dark

        /// Value written to `Contents/Info.plist`'s `CFBundleIconFile` key.
        var bundleIconFileName: String {
            switch self {
            case .light: return "AppIcon"
            case .dark: return "AppIcon-dark"
            }
        }
    }

    nonisolated static let appearanceDefaultsKey = "UnboundFS.AppearanceMode"

    nonisolated static func resolveVariant(for appearanceMode: AppAppearanceMode) -> ResolvedVariant {
        appearanceMode.isDark ? .dark : .light
    }

    /// Reads the saved UserDefaults theme preference (safe to call from background tasks such as
    /// `InAppUpdater` or `PersistentCodeSigner` before signing a staged bundle).
    nonisolated static func resolveSavedVariantFromDefaults() -> ResolvedVariant {
        let mode = UserDefaults.standard.string(forKey: appearanceDefaultsKey)
            .flatMap(AppAppearanceMode.init(rawValue:)) ?? .dark
        return resolveVariant(for: mode)
    }

    /// Loads the official bundled 1024px Shear Light or Dark icon PNG for previews or `NSApp`.
    static func loadBundledIcon(variant: ResolvedVariant) -> NSImage? {
        let resourceName = (variant == .dark) ? "AppIcon-dark" : "AppIcon-light"
        if let url = Bundle.main.url(forResource: resourceName, withExtension: "png"),
           let image = NSImage(contentsOf: url) {
            return image
        }
        return nil
    }

    /// Applies the resolved icon variant immediately to the running `NSApplication`.
    @discardableResult
    func applyRunningAppIcon(for appearanceMode: AppAppearanceMode) -> ResolvedVariant {
        let variant = Self.resolveVariant(for: appearanceMode)
        if let image = Self.loadBundledIcon(variant: variant), let app = NSApp {
            app.applicationIconImage = image
        }
        return variant
    }
}
#endif
