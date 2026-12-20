// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation

/// A process currently holding one or more open file handles or working directories
/// on a mounted NTFS volume, preventing clean unmount or Safe Eject.
public struct BlockingVolumeProcess: Identifiable, Sendable, Equatable {
    public var id: Int32 { pid }
    /// POSIX process identifier.
    public let pid: Int32
    /// Raw command name reported by `lsof` (unescaped).
    public let processName: String
    /// Human-friendly display name suitable for UI banners.
    public let displayName: String
    /// Total number of distinct open paths on the target volume held by this process.
    public let openFileCount: Int
    /// Up to a few representative paths (relative to the mount point when possible).
    public let samplePaths: [String]

    public init(
        pid: Int32,
        processName: String,
        displayName: String,
        openFileCount: Int,
        samplePaths: [String]
    ) {
        self.pid = pid
        self.processName = processName
        self.displayName = displayName
        self.openFileCount = openFileCount
        self.samplePaths = samplePaths
    }
}

/// Inspects active processes holding open files on a managed `/Volumes/<name>` mount point
/// using `/usr/sbin/lsof` via the deadlock-free `SystemProcessRunner`.
public enum VolumeProcessInspector {
    private static let ignoredProcessNames: Set<String> = [
        "ntfs-3g",
        "mount_nfs"
    ]

    /// Decodes `lsof -F c` `\xHH` byte escapes (for example, `Google\x20Chrome` -> `Google Chrome`).
    public static func unescapeLsofCommandName(_ raw: String) -> String {
        guard raw.contains("\\x") else { return raw }
        var bytes: [UInt8] = []
        let utf8 = Array(raw.utf8)
        bytes.reserveCapacity(utf8.count)

        var idx = 0
        while idx < utf8.count {
            if utf8[idx] == 0x5C, // '\'
               idx + 3 < utf8.count,
               utf8[idx + 1] == 0x78, // 'x'
               let hi = hexValue(utf8[idx + 2]),
               let lo = hexValue(utf8[idx + 3]) {
                bytes.append((hi << 4) | lo)
                idx += 4
            } else {
                bytes.append(utf8[idx])
                idx += 1
            }
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// Maps macOS background daemon and helper names to clear, user-friendly labels.
    public static func friendlyDisplayName(for rawProcessName: String) -> String {
        let cleaned = unescapeLsofCommandName(rawProcessName)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return "Unknown Process" }

        switch cleaned {
        case "mds", "mds_stores", "mdworker", "mdworker_shared", "mdsync":
            return "Spotlight Indexing"
        case "QuickLookSatellite", "QuickLookUIService", "quicklookd", "QLThumbnailExtension":
            return "Quick Look Preview"
        case "fseventsd":
            return "macOS File Events (fseventsd)"
        case "revisiond":
            return "macOS Document Versions"
        case "fileproviderd":
            return "macOS File Provider"
        case "zsh", "bash", "sh", "fish":
            return "Terminal Shell (\(cleaned))"
        default:
            return cleaned
        }
    }

    /// Pure, cross-platform parser for `lsof -F pcn` field output.
    public static func parseLsofFieldOutput(
        _ output: String,
        mountPoint: String,
        excludingPID: Int32? = nil,
        maxSamplePathsPerProcess: Int = 3
    ) -> [BlockingVolumeProcess] {
        let normalizedMount = normalizeMountPoint(mountPoint)
        guard !normalizedMount.isEmpty else { return [] }

        struct Accumulator {
            let pid: Int32
            var rawName: String
            var seenPaths: Set<String> = []
            var orderedPaths: [String] = []
        }

        var byPID: [Int32: Accumulator] = [:]
        var currentPID: Int32?
        var currentRawName: String = ""

        for rawLine in output.components(separatedBy: .newlines) {
            guard let tag = rawLine.first else { continue }
            let value = String(rawLine.dropFirst())

            switch tag {
            case "p":
                if let parsedPID = Int32(value), parsedPID > 0 {
                    currentPID = parsedPID
                    currentRawName = byPID[parsedPID]?.rawName ?? ""
                } else {
                    currentPID = nil
                    currentRawName = ""
                }

            case "c":
                guard let pid = currentPID else { continue }
                let decoded = unescapeLsofCommandName(value)
                currentRawName = decoded
                if var existing = byPID[pid] {
                    if existing.rawName.isEmpty {
                        existing.rawName = decoded
                        byPID[pid] = existing
                    }
                }

            case "n":
                guard let pid = currentPID else { continue }
                if let excludingPID, pid == excludingPID { continue }
                let trimmedPath = value.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmedPath.isEmpty else { continue }

                // Accept paths residing at or beneath the mount point.
                let isUnderMount = (trimmedPath == normalizedMount)
                    || trimmedPath.hasPrefix(normalizedMount + "/")
                guard isUnderMount else { continue }

                let relativePath = formatRelativePath(trimmedPath, mountPoint: normalizedMount)
                var acc = byPID[pid] ?? Accumulator(pid: pid, rawName: currentRawName)
                if acc.rawName.isEmpty && !currentRawName.isEmpty {
                    acc.rawName = currentRawName
                }
                if !acc.seenPaths.contains(relativePath) {
                    acc.seenPaths.insert(relativePath)
                    acc.orderedPaths.append(relativePath)
                }
                byPID[pid] = acc

            default:
                continue
            }
        }

        let results: [BlockingVolumeProcess] = byPID.values.compactMap { acc in
            let rawName = acc.rawName.isEmpty ? "PID \(acc.pid)" : acc.rawName
            guard !ignoredProcessNames.contains(rawName) else { return nil }
            guard !acc.orderedPaths.isEmpty else { return nil }

            let sampleCap = max(0, maxSamplePathsPerProcess)
            return BlockingVolumeProcess(
                pid: acc.pid,
                processName: rawName,
                displayName: friendlyDisplayName(for: rawName),
                openFileCount: acc.orderedPaths.count,
                samplePaths: Array(acc.orderedPaths.prefix(sampleCap))
            )
        }

        return results.sorted { lhs, rhs in
            if lhs.openFileCount != rhs.openFileCount {
                return lhs.openFileCount > rhs.openFileCount
            }
            let nameOrder = lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName)
            if nameOrder != .orderedSame {
                return nameOrder == .orderedAscending
            }
            return lhs.pid < rhs.pid
        }
    }

    /// Queries `/usr/sbin/lsof` for active processes holding open handles on `mountPoint`.
    /// Never throws; returns an empty array if no blockers are found or `lsof` is unavailable.
    public static func inspectBlockingProcesses(
        mountPoint: String,
        currentPID: Int32 = ProcessInfo.processInfo.processIdentifier,
        lsofPath: String = "/usr/sbin/lsof",
        processRunner: any ProcessRunning = SystemProcessRunner()
    ) -> [BlockingVolumeProcess] {
        let normalized = normalizeMountPoint(mountPoint)
        guard PhysicalMountCoordinator.isValidManagedMountPoint(normalized) else {
            return []
        }

        // `-w` suppresses non-fatal warnings; `-n -P` disables reverse DNS/port lookups
        // so loopback NFS mounts return immediately without network stalls.
        guard let result = try? processRunner.run(
            executablePath: lsofPath,
            arguments: ["-w", "-n", "-P", "-F", "pcn", "--", normalized],
            environment: [:]
        ) else {
            return []
        }

        // `lsof` exits 1 when zero open files match; parse any emitted stdout cleanly.
        guard !result.stdout.isEmpty else { return [] }
        return parseLsofFieldOutput(
            result.stdout,
            mountPoint: normalized,
            excludingPID: currentPID
        )
    }

    private static func normalizeMountPoint(_ mountPoint: String) -> String {
        var trimmed = mountPoint.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.count > 1 && trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        return trimmed
    }

    private static func formatRelativePath(_ path: String, mountPoint: String) -> String {
        if path == mountPoint {
            return "/ (root directory)"
        }
        let prefix = mountPoint + "/"
        if path.hasPrefix(prefix) {
            return String(path.dropFirst(prefix.count))
        }
        return path
    }

    private static func hexValue(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 0x30...0x39: return byte - 0x30
        case 0x41...0x46: return byte - 0x41 + 10
        case 0x61...0x66: return byte - 0x61 + 10
        default: return nil
        }
    }
}
