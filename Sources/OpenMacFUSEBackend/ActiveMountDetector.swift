// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation

/// Represents an external NTFS partition currently mounted Read/Write by UnboundFS
/// via OpenMacFUSE + `ntfs-3g`, discovered from live OS process and mount tables.
public struct ActiveManagedMount: Sendable, Equatable {
    /// External BSD partition identifier (e.g., `disk17s1`).
    public let bsdName: String
    /// Active mount point directly under `/Volumes/` (e.g., `/Volumes/ESD-ISO`).
    public let mountPoint: String

    public init(bsdName: String, mountPoint: String) {
        self.bsdName = bsdName
        self.mountPoint = mountPoint
    }
}

/// Detects already-active UnboundFS OpenMacFUSE Read/Write mounts so the menu bar app
/// cleanly recovers its state after app restarts, crashes, or macOS sleep/wake cycles.
public enum ActiveOpenMacFUSEMountDetector {
    /// Pure, cross-platform parser matching live `ps -axo args` OpenMacFUSE `ntfs-3g`
    /// invocations against active `/sbin/mount` entries.
    public static func parseActiveMounts(psOutput: String, mountOutput: String) -> [ActiveManagedMount] {
        let mountedVolumes = parseMountedVolumePaths(from: mountOutput)
        guard !mountedVolumes.isEmpty else { return [] }

        var results: [ActiveManagedMount] = []
        var seenBSDs: Set<String> = []

        for rawLine in psOutput.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty,
                  line.contains("ntfs-3g"),
                  line.contains("openmacfuse_") else {
                continue
            }

            // Expected trailing argv emitted by unboundfs-privileged-mount.sh:
            //   .../ntfs-3g -o rw,...,openmacfuse_nfc=1,... /dev/disk17s1 /Volumes/ESD-ISO
            // Supports volume names with spaces (e.g. /Volumes/New Volume).
            guard let mountMarker = line.range(of: " /Volumes/", options: .backwards) else {
                continue
            }
            let mountPoint = String(line[mountMarker.lowerBound...])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard PhysicalMountCoordinator.isValidManagedMountPoint(mountPoint),
                  mountedVolumes.contains(mountPoint) else {
                continue
            }

            let prefixBeforeMount = String(line[..<mountMarker.lowerBound])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard let lastToken = prefixBeforeMount.split(whereSeparator: { $0 == " " || $0 == "\t" }).last else {
                continue
            }

            let deviceToken = String(lastToken)
            let bsdName: String
            if deviceToken.hasPrefix("/dev/r") {
                bsdName = String(deviceToken.dropFirst("/dev/r".count))
            } else if deviceToken.hasPrefix("/dev/") {
                bsdName = String(deviceToken.dropFirst("/dev/".count))
            } else {
                continue
            }

            guard PhysicalMountCoordinator.isValidExternalPartitionBSDName(bsdName),
                  !seenBSDs.contains(bsdName) else {
                continue
            }

            seenBSDs.insert(bsdName)
            results.append(ActiveManagedMount(bsdName: bsdName, mountPoint: mountPoint))
        }

        return results
    }

    /// Extracts active `/Volumes/<name>` mount points from `/sbin/mount` output lines
    /// of the form `<source> on /Volumes/<name> (<options>)`.
    internal static func parseMountedVolumePaths(from mountOutput: String) -> Set<String> {
        var paths: Set<String> = []
        for line in mountOutput.components(separatedBy: .newlines) {
            guard let onRange = line.range(of: " on /Volumes/"),
                  let parenRange = line.range(of: " (", options: .backwards, range: onRange.upperBound..<line.endIndex) else {
                continue
            }
            let mountPoint = "/Volumes/" + String(line[onRange.upperBound..<parenRange.lowerBound])
            if PhysicalMountCoordinator.isValidManagedMountPoint(mountPoint) {
                paths.insert(mountPoint)
            }
        }
        return paths
    }

    /// Queries the live macOS process and mount tables to recover active UnboundFS
    /// OpenMacFUSE Read/Write mounts whose backing `/dev/<bsdName>` block device still exists.
    public static func detectLiveMounts(
        processRunner: any ProcessRunning = SystemProcessRunner(),
        deviceExists: (String) -> Bool = { FileManager.default.fileExists(atPath: "/dev/\($0)") }
    ) -> [ActiveManagedMount] {
        let all = detectAllRecordedMounts(processRunner: processRunner)
        return all.filter { deviceExists($0.bsdName) }
    }

    /// Returns orphaned OpenMacFUSE mounts still lingering in the mount table after a USB
    /// drive was physically unplugged without Safe Eject (`/dev/<bsdName>` no longer exists).
    public static func detectStaleMounts(
        processRunner: any ProcessRunning = SystemProcessRunner(),
        deviceExists: (String) -> Bool = { FileManager.default.fileExists(atPath: "/dev/\($0)") }
    ) -> [ActiveManagedMount] {
        let all = detectAllRecordedMounts(processRunner: processRunner)
        return all.filter { !deviceExists($0.bsdName) }
    }

    private static func detectAllRecordedMounts(
        processRunner: any ProcessRunning
    ) -> [ActiveManagedMount] {
        guard let psResult = try? processRunner.run(
            executablePath: "/bin/ps",
            arguments: ["-axo", "args"],
            environment: [:]
        ), psResult.exitCode == 0 else {
            return []
        }

        guard let mountResult = try? processRunner.run(
            executablePath: "/sbin/mount",
            arguments: [],
            environment: [:]
        ), mountResult.exitCode == 0 else {
            return []
        }

        return parseActiveMounts(psOutput: psResult.stdout, mountOutput: mountResult.stdout)
    }
}
