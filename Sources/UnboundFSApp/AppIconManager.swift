// SPDX-License-Identifier: GPL-2.0-or-later

#if os(macOS)
import AppKit
import Foundation

/// Resolves and applies the user's chosen Light or Dark Shear app icon cleanly without
/// adding resource-fork / FinderInfo detritus (which macOS `codesign --strict` forbids).
///
/// - The running `NSApplication` icon updates instantaneously for every user.
/// - The `.app` bundle icon in Finder / Applications / Launchpad updates cleanly via
///   `CFBundleIconFile` (`AppIcon` vs `AppIcon-dark`) + atomic Persistent App Identity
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
    nonisolated static let iconChoiceDefaultsKey = "UnboundFS.AppIconChoice"

    nonisolated static func resolveVariant(
        iconChoice: AppIconChoice,
        appearanceMode: AppAppearanceMode
    ) -> ResolvedVariant {
        switch iconChoice {
        case .light:
            return .light
        case .dark:
            return .dark
        case .matchTheme:
            return appearanceMode.resolvesToDark ? .dark : .light
        }
    }

    /// Reads the saved UserDefaults preference (safe to call from background tasks such as
    /// `InAppUpdater` or `PersistentCodeSigner` before signing a staged bundle).
    nonisolated static func resolveSavedVariantFromDefaults() -> ResolvedVariant {
        let defaults = UserDefaults.standard
        let mode = defaults.string(forKey: appearanceDefaultsKey)
            .flatMap(AppAppearanceMode.init(rawValue:)) ?? .dark
        let choice = defaults.string(forKey: iconChoiceDefaultsKey)
            .flatMap(AppIconChoice.init(rawValue:)) ?? .matchTheme
        return resolveVariant(iconChoice: choice, appearanceMode: mode)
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
    func applyRunningAppIcon(
        iconChoice: AppIconChoice,
        appearanceMode: AppAppearanceMode
    ) -> ResolvedVariant {
        let variant = Self.resolveVariant(iconChoice: iconChoice, appearanceMode: appearanceMode)
        if let image = Self.loadBundledIcon(variant: variant), let app = NSApp {
            app.applicationIconImage = image
        }
        return variant
    }
}
#endif
