// SPDX-License-Identifier: GPL-2.0-or-later

#if os(macOS)
import AppKit
import Foundation
import UniformTypeIdentifiers

/// Manages clean, auto-cleaned Finder Bookmark Aliases on `~/Desktop/` for active
/// OpenMacFUSE Read/Write NTFS volumes.
///
/// Because OpenMacFUSE mounts with `-o nobrowse` to prevent macOS Finder from showing
/// a confusing `127.0.0.1` loopback server in Locations, presenting active R/W volumes
/// directly on the Desktop with a native macOS External Drive icon gives users
/// immediate double-click and drag-and-drop access — and automatically disappears
/// upon Eject, Disable R/W, or abrupt drive removal.
///
/// Safety invariants:
/// - Never overwrites an existing user file, folder, or unmanaged alias on Desktop.
/// - Never writes custom icons or hidden files onto the NTFS volume itself (icons are
///   attached only to the local APFS bookmark alias file on `~/Desktop/`).
/// - Strictly verifies `URLResourceValues.isAliasFile == true` before deleting any
///   tracked path so real user data can never be removed.
@MainActor
final class DesktopVolumeShortcutManager {
    private static let managedPathsDefaultsKey = "UnboundFS.ManagedDesktopShortcutPathsV1"

    /// Maps `mountPoint` (e.g. `"/Volumes/New Volume"`) -> Desktop alias path (e.g. `"/Users/x/Desktop/New Volume"`).
    private var managedShortcutsByMountPoint: [String: String] = [:]

    init() {
        if let saved = UserDefaults.standard.dictionary(forKey: Self.managedPathsDefaultsKey) as? [String: String] {
            self.managedShortcutsByMountPoint = saved
        }
    }

    /// Reconciles Desktop aliases with the exact set of currently active managed R/W mounts.
    /// Removes stale/unmounted aliases and (when `enabled`) creates aliases for active mounts.
    func syncShortcuts(
        activeMountPoints: Set<String>,
        enabled: Bool,
        log: ((String) -> Void)? = nil
    ) {
        let fm = FileManager.default
        var changed = false

        // 1. Remove any managed shortcut that is no longer active, no longer mounted, or disabled.
        let trackedEntries = Array(managedShortcutsByMountPoint)
        for (mountPoint, aliasPath) in trackedEntries {
            let shouldKeep = enabled && activeMountPoints.contains(mountPoint) && fm.fileExists(atPath: mountPoint)
            if !shouldKeep {
                removeManagedAliasIfSafe(atPath: aliasPath)
                managedShortcutsByMountPoint.removeValue(forKey: mountPoint)
                changed = true
                log?("Removed Desktop shortcut at \(aliasPath)")
            }
        }

        // 2. Ensure every active R/W mount has a Desktop alias when enabled.
        if enabled {
            let desktopURL = fm.homeDirectoryForCurrentUser.appendingPathComponent("Desktop", isDirectory: true)
            if fm.fileExists(atPath: desktopURL.path) {
                for mountPoint in activeMountPoints.sorted() {
                    guard fm.fileExists(atPath: mountPoint) else { continue }
                    if let existingAliasPath = managedShortcutsByMountPoint[mountPoint],
                       fm.fileExists(atPath: existingAliasPath) {
                        applyExternalDriveIcon(toAliasAt: existingAliasPath)
                        continue
                    }
                    if let createdPath = createDesktopAlias(forMountPoint: mountPoint, in: desktopURL) {
                        managedShortcutsByMountPoint[mountPoint] = createdPath
                        changed = true
                        log?("Created Desktop drive icon at \(createdPath) -> \(mountPoint)")
                    }
                }
            }
        }

        if changed {
            persist()
        }
    }

    /// Removes all UnboundFS-managed Desktop aliases (used on clean Disable R/W & Quit).
    func removeAllManagedShortcuts() {
        for aliasPath in managedShortcutsByMountPoint.values {
            removeManagedAliasIfSafe(atPath: aliasPath)
        }
        managedShortcutsByMountPoint.removeAll()
        persist()
    }

    private func createDesktopAlias(forMountPoint mountPoint: String, in desktopURL: URL) -> String? {
        let fm = FileManager.default
        let targetURL = URL(fileURLWithPath: mountPoint, isDirectory: true)
        let baseName = targetURL.lastPathComponent
        guard !baseName.isEmpty, baseName != "/", baseName != ".", baseName != ".." else {
            return nil
        }

        // Pick a safe non-colliding Desktop filename; never overwrite any existing user item.
        var candidateURL = desktopURL.appendingPathComponent(baseName, isDirectory: false)
        if fm.fileExists(atPath: candidateURL.path) {
            if isAliasPointing(atPath: candidateURL.path, toMountPoint: mountPoint) {
                applyExternalDriveIcon(toAliasAt: candidateURL.path)
                return candidateURL.path
            }
            // Try clean suffix so we never touch an existing user folder/file with the same name.
            candidateURL = desktopURL.appendingPathComponent("\(baseName) (NTFS)", isDirectory: false)
            if fm.fileExists(atPath: candidateURL.path) {
                if isAliasPointing(atPath: candidateURL.path, toMountPoint: mountPoint) {
                    applyExternalDriveIcon(toAliasAt: candidateURL.path)
                    return candidateURL.path
                }
                return nil
            }
        }

        do {
            let bookmarkData = try targetURL.bookmarkData(
                options: .suitableForBookmarkFile,
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
            try URL.writeBookmarkData(bookmarkData, to: candidateURL)
            applyExternalDriveIcon(toAliasAt: candidateURL.path)
            return candidateURL.path
        } catch {
            return nil
        }
    }

    private func applyExternalDriveIcon(toAliasAt aliasPath: String) {
        guard let icon = Self.loadNativeExternalDriveIcon() else { return }
        // Sets custom icon strictly on the local APFS bookmark alias file (never touches NTFS volume).
        NSWorkspace.shared.setIcon(icon, forFile: aliasPath, options: [])
        NSWorkspace.shared.noteFileSystemChanged(aliasPath)
    }

    private func removeManagedAliasIfSafe(atPath aliasPath: String) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: aliasPath) else { return }
        let url = URL(fileURLWithPath: aliasPath)
        // Strict safety check: ONLY delete if macOS confirms this item is an alias file.
        let values = try? url.resourceValues(forKeys: [.isAliasFileKey, .isRegularFileKey, .isDirectoryKey])
        guard values?.isAliasFile == true, values?.isDirectory != true else {
            return
        }
        try? fm.removeItem(at: url)
    }

    private func isAliasPointing(atPath aliasPath: String, toMountPoint mountPoint: String) -> Bool {
        let url = URL(fileURLWithPath: aliasPath)
        guard let values = try? url.resourceValues(forKeys: [.isAliasFileKey]),
              values.isAliasFile == true,
              let resolved = try? URL(resolvingAliasFileAt: url, options: [.withoutUI, .withoutMounting]) else {
            return false
        }
        return resolved.standardizedFileURL.path == URL(fileURLWithPath: mountPoint).standardizedFileURL.path
    }

    private func persist() {
        UserDefaults.standard.set(managedShortcutsByMountPoint, forKey: Self.managedPathsDefaultsKey)
    }

    /// Loads Apple's genuine macOS External / Removable Drive `.icns` icon (orange/silver
    /// disk icon from `IOStorageFamily.kext` / `IOSCSIArchitectureModelFamily.kext`, falling back
    /// to the root volume's silver disk icon so Desktop aliases never display as a blue folder).
    private static func loadNativeExternalDriveIcon() -> NSImage? {
        let candidatePaths = [
            "/System/Library/Extensions/IOStorageFamily.kext/Contents/Resources/External.icns",
            "/System/Library/Extensions/IOStorageFamily.kext/Contents/Resources/Removable.icns",
            "/System/Library/Extensions/IOSCSIArchitectureModelFamily.kext/Contents/Resources/Removable.icns",
            "/System/Library/Extensions/IOStorageFamily.kext/Contents/Resources/Internal.icns",
            "/System/Library/CoreServices/CoreTypes.bundle/Contents/Resources/GenericHardDiskIcon.icns"
        ]
        for fullPath in candidatePaths {
            if FileManager.default.fileExists(atPath: fullPath),
               let image = NSImage(contentsOfFile: fullPath),
               image.isValid {
                return image
            }
        }
        // Guaranteed native silver macOS disk icon (same as Macintosh HD) instead of generic folder.
        return NSWorkspace.shared.icon(forFile: "/")
    }
}
#endif
