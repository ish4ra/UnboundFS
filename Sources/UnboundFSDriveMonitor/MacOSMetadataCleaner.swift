// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Summary of macOS Finder/Spotlight clutter removed from a mounted external NTFS volume.
public struct MetadataCleanResult: Sendable, Equatable {
    public let filesRemoved: Int
    public let directoriesRemoved: Int
    public let bytesReclaimed: UInt64
    public let skippedCount: Int

    public init(
        filesRemoved: Int,
        directoriesRemoved: Int,
        bytesReclaimed: UInt64,
        skippedCount: Int
    ) {
        self.filesRemoved = filesRemoved
        self.directoriesRemoved = directoriesRemoved
        self.bytesReclaimed = bytesReclaimed
        self.skippedCount = skippedCount
    }

    public var totalItemsRemoved: Int {
        filesRemoved + directoriesRemoved
    }

    public func summaryText(volumeName: String) -> String {
        if totalItemsRemoved == 0 {
            return "\(volumeName) is already clean — no macOS .DS_Store or AppleDouble junk found."
        }
        let reclaimed = DriveDiagnosticsPresenter.formatByteCount(bytesReclaimed)
        let itemLabel = totalItemsRemoved == 1 ? "item" : "items"
        return "Cleaned \(totalItemsRemoved) macOS junk \(itemLabel) from \(volumeName) (\(reclaimed) reclaimed)."
    }
}

/// Safely removes macOS-generated metadata clutter (`.DS_Store`, AppleDouble-verified `._*`
/// resource-fork sidecars, and root `.Trashes` / `.TemporaryItems` / `.fseventsd` /
/// `.Spotlight-V100` directories) from mounted external NTFS drives so Windows & Smart TVs
/// stay clean.
///
/// Implementation & safety invariants:
/// - Uses direct POSIX `opendir`/`readdir`/`lstat`/`unlink` instead of `FileManager.contentsOfDirectory`,
///   because macOS Foundation's `CFURLEnumerator` silently hides `._*` AppleDouble sidecars.
/// - Production invocations strictly require a single-level `/Volumes/<name>` mount path.
/// - Never follows or deletes symbolic links (`lstat` `S_IFLNK` + `O_NOFOLLOW`).
/// - Deletes `._*` files ONLY after verifying the 4-byte AppleDouble magic header
///   (`00 05 16 07`) so ordinary user files whose names begin with `._` are untouched.
/// - Bounds traversal depth and total scanned entries so pathological trees never hang.
public enum MacOSMetadataCleaner {
    /// Standard RFC 1740 AppleDouble header magic (`0x00051607`).
    public static let appleDoubleMagic: [UInt8] = [0x00, 0x05, 0x16, 0x07]

    /// Root-level macOS metadata directories safe to remove on external NTFS drives.
    public static let rootJunkDirectoryNames: Set<String> = [
        ".Trashes",
        ".TemporaryItems",
        ".fseventsd",
        ".Spotlight-V100"
    ]

    /// Validates that `path` sits directly under `/Volumes/<name>` with zero path traversal.
    public static func isAllowedVolumeMountPoint(_ path: String) -> Bool {
        let normalized = normalizePath(path)
        guard normalized.hasPrefix("/Volumes/") else { return false }
        let component = String(normalized.dropFirst("/Volumes/".count))
        guard !component.isEmpty,
              component != ".",
              component != "..",
              !component.contains("/"),
              !component.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else {
            return false
        }
        return true
    }

    /// Returns `true` strictly when `path` is a regular non-symlink file beginning with the
    /// 4-byte AppleDouble magic signature (`00 05 16 07`).
    public static func isAppleDoubleFile(atPath path: String) -> Bool {
        var st = stat()
        guard lstat(path, &st) == 0 else { return false }
        guard (st.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG) else { return false }

        let fd = open(path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else { return false }
        defer { close(fd) }

        var header = [UInt8](repeating: 0, count: 4)
        let bytesRead = read(fd, &header, 4)
        return bytesRead == 4 && header == appleDoubleMagic
    }

    /// Scans `volumeMountPoint` iteratively via POSIX `opendir`/`readdir` (without following
    /// symlinks) and removes verified macOS metadata junk. Never throws; unreadable items are
    /// tallied in `skippedCount`.
    public static func clean(
        volumeMountPoint: String,
        allowAnyDirectoryForTesting: Bool = false,
        maxDepth: Int = 32,
        maxScannedEntries: Int = 100_000
    ) -> MetadataCleanResult {
        let normalizedRoot = normalizePath(volumeMountPoint)
        guard !normalizedRoot.isEmpty else {
            return MetadataCleanResult(filesRemoved: 0, directoriesRemoved: 0, bytesReclaimed: 0, skippedCount: 0)
        }
        if !allowAnyDirectoryForTesting && !isAllowedVolumeMountPoint(normalizedRoot) {
            return MetadataCleanResult(filesRemoved: 0, directoriesRemoved: 0, bytesReclaimed: 0, skippedCount: 0)
        }

        // Verify the root itself is a real directory and not a symlink.
        var rootStat = stat()
        guard lstat(normalizedRoot, &rootStat) == 0,
              (rootStat.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR) else {
            return MetadataCleanResult(filesRemoved: 0, directoriesRemoved: 0, bytesReclaimed: 0, skippedCount: 0)
        }

        let fm = FileManager.default
        var filesRemoved = 0
        var directoriesRemoved = 0
        var bytesReclaimed: UInt64 = 0
        var skippedCount = 0
        var scannedEntries = 0

        var stack: [(path: String, depth: Int)] = [(normalizedRoot, 0)]

        while let (dirPath, depth) = stack.popLast() {
            if scannedEntries >= maxScannedEntries {
                break
            }

            guard let names = listDirectoryNamesPOSIX(atPath: dirPath) else {
                skippedCount += 1
                continue
            }

            for name in names {
                scannedEntries += 1
                if scannedEntries > maxScannedEntries {
                    break
                }

                let childPath = dirPath + "/" + name
                var st = stat()
                guard lstat(childPath, &st) == 0 else {
                    skippedCount += 1
                    continue
                }

                let fileType = st.st_mode & mode_t(S_IFMT)
                if fileType == mode_t(S_IFLNK) {
                    // Never follow or delete symbolic links.
                    continue
                }

                if depth == 0 && fileType == mode_t(S_IFDIR) && rootJunkDirectoryNames.contains(name) {
                    let dirSize = estimateDirectorySizePOSIX(atPath: childPath, maxEntries: 4096)
                    do {
                        try fm.removeItem(atPath: childPath)
                        directoriesRemoved += 1
                        bytesReclaimed &+= dirSize
                    } catch {
                        skippedCount += 1
                    }
                    continue
                }

                if fileType == mode_t(S_IFREG) {
                    let shouldRemove: Bool
                    if name == ".DS_Store" {
                        shouldRemove = true
                    } else if name.hasPrefix("._") {
                        shouldRemove = isAppleDoubleFile(atPath: childPath)
                    } else {
                        shouldRemove = false
                    }

                    if shouldRemove {
                        let size = UInt64(max(0, st.st_size))
                        if unlink(childPath) == 0 {
                            filesRemoved += 1
                            bytesReclaimed &+= size
                        } else {
                            skippedCount += 1
                        }
                    }
                } else if fileType == mode_t(S_IFDIR) && depth < maxDepth {
                    stack.append((childPath, depth + 1))
                }
            }
        }

        return MetadataCleanResult(
            filesRemoved: filesRemoved,
            directoriesRemoved: directoriesRemoved,
            bytesReclaimed: bytesReclaimed,
            skippedCount: skippedCount
        )
    }

    /// Reads raw directory entry names via POSIX `opendir`/`readdir` so macOS never conceals
    /// `._*` AppleDouble files (unlike `FileManager.contentsOfDirectory`).
    private static func listDirectoryNamesPOSIX(atPath path: String) -> [String]? {
        guard let dir = opendir(path) else { return nil }
        defer { closedir(dir) }

        var names: [String] = []
        while let entryPtr = readdir(dir) {
            var entry = entryPtr.pointee
            let name: String = withUnsafeBytes(of: &entry.d_name) { rawBuffer in
                guard let base = rawBuffer.baseAddress?.assumingMemoryBound(to: CChar.self) else {
                    return ""
                }
                return String(cString: base)
            }
            if name.isEmpty || name == "." || name == ".." {
                continue
            }
            names.append(name)
        }
        return names
    }

    private static func estimateDirectorySizePOSIX(atPath rootPath: String, maxEntries: Int) -> UInt64 {
        var total: UInt64 = 0
        var visited = 0
        var stack: [String] = [rootPath]

        while let dirPath = stack.popLast(), visited < maxEntries {
            guard let names = listDirectoryNamesPOSIX(atPath: dirPath) else { continue }
            for name in names {
                visited += 1
                if visited > maxEntries { break }
                let childPath = dirPath + "/" + name
                var st = stat()
                guard lstat(childPath, &st) == 0 else { continue }
                let fileType = st.st_mode & mode_t(S_IFMT)
                if fileType == mode_t(S_IFLNK) { continue }
                if fileType == mode_t(S_IFREG) {
                    total &+= UInt64(max(0, st.st_size))
                } else if fileType == mode_t(S_IFDIR) {
                    stack.append(childPath)
                }
            }
        }
        return total
    }

    private static func normalizePath(_ path: String) -> String {
        var trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.count > 1 && trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        return trimmed
    }
}
