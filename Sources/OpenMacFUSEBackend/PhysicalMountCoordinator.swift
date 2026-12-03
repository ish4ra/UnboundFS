// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation
import UnboundFSCore

/// Result of attempting an explicit user-authorized physical NTFS Read/Write remount.
public enum PhysicalRemountOutcome: Sendable, Equatable {
    case mountedReadWrite(mountPoint: String, report: VolumeSafetyReport)
    case blockedBySafetyGate(report: VolumeSafetyReport)
}

/// Errors raised by `PhysicalMountCoordinator` when validating inputs or invoking
/// macOS administrator authorization.
public enum PhysicalMountCoordinatorError: Error, Equatable, CustomStringConvertible {
    case invalidExternalPartitionName(String)
    case invalidExternalWholeDiskName(String)
    case invalidMountPoint(String)
    case missingBundledTool(path: String)
    case authorizationCancelled
    case helperFailed(exitCode: Int32, message: String)
    case malformedHelperResponse(detail: String)

    public var description: String {
        switch self {
        case .invalidExternalPartitionName(let name):
            return "Refused unsafe or internal partition identifier '\(name)'. Only external partitions (disk1s1+) are permitted."
        case .invalidExternalWholeDiskName(let name):
            return "Refused unsafe or internal whole-disk identifier '\(name)'."
        case .invalidMountPoint(let path):
            return "Refused unsafe mount point '\(path)'. Managed mounts must reside directly under /Volumes/."
        case .missingBundledTool(let path):
            return "Required bundled helper is missing or not executable: \(path)"
        case .authorizationCancelled:
            return "Administrator authorization was cancelled."
        case .helperFailed(let exitCode, let message):
            let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty
                ? "Privileged mount helper failed (exit code \(exitCode))."
                : "Privileged mount helper failed (exit code \(exitCode)): \(trimmed)"
        case .malformedHelperResponse(let detail):
            return "Unable to parse response from privileged mount helper: \(detail)"
        }
    }
}

/// Locations of the bundled binaries required for physical NTFS mount management.
public struct PrivilegedToolPaths: Sendable, Equatable {
    public let helperScriptPath: String
    public let inspectBinaryPath: String
    public let ntfs3gBinaryPath: String
    public let osascriptPath: String

    public init(
        helperScriptPath: String,
        inspectBinaryPath: String,
        ntfs3gBinaryPath: String,
        osascriptPath: String = "/usr/bin/osascript"
    ) {
        self.helperScriptPath = helperScriptPath
        self.inspectBinaryPath = inspectBinaryPath
        self.ntfs3gBinaryPath = ntfs3gBinaryPath
        self.osascriptPath = osascriptPath
    }

    /// Resolves bundled helpers inside `UnboundFS.app/Contents/Resources/bin/`.
    public static func fromAppBundle(_ bundle: Bundle = .main) -> PrivilegedToolPaths? {
        guard let resourceURL = bundle.resourceURL else { return nil }
        let binDir = resourceURL.appendingPathComponent("bin", isDirectory: true)
        return PrivilegedToolPaths(
            helperScriptPath: binDir.appendingPathComponent("unboundfs-privileged-mount.sh").path,
            inspectBinaryPath: binDir.appendingPathComponent("unboundfs-inspect").path,
            ntfs3gBinaryPath: binDir.appendingPathComponent("ntfs-3g").path
        )
    }
}

/// Coordinates administrator-authorized physical NTFS inspection, guarded Read/Write
/// remounting via OpenMacFUSE + `ntfs-3g`, switching back to macOS Read-Only, and safe eject.
///
/// Security invariants:
/// - Rejects `disk0` / `disk0s*` (internal macOS system disk) and any non-BSD characters.
/// - Never interpolates untrusted strings directly into shell code; every argument is
///   strictly validated and POSIX single-quoted before passing to the bundled helper script.
/// - Runs `unboundfs-inspect --json` (`O_RDONLY`) before unmounting or mounting Read/Write.
public struct PhysicalMountCoordinator: Sendable {
    public let toolPaths: PrivilegedToolPaths
    private let processRunner: any ProcessRunning
    private let verifyExecutables: Bool

    public init(
        toolPaths: PrivilegedToolPaths,
        processRunner: any ProcessRunning = SystemProcessRunner(),
        verifyExecutables: Bool = true
    ) {
        self.toolPaths = toolPaths
        self.processRunner = processRunner
        self.verifyExecutables = verifyExecutables
    }

    // MARK: - Strict Input Validation

    /// Accepts strictly external partition BSD names (`disk1s1` through `disk999s999`),
    /// explicitly rejecting `disk0*` (internal boot disk) and any shell metacharacters.
    public static func isValidExternalPartitionBSDName(_ bsdName: String) -> Bool {
        guard bsdName.hasPrefix("disk") else { return false }
        let rest = bsdName.dropFirst(4)
        let parts = rest.split(separator: "s", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return false }
        guard let diskNum = Int(parts[0]), diskNum >= 1,
              let sliceNum = Int(parts[1]), sliceNum >= 1 else {
            return false
        }
        return parts[0].allSatisfy(\.isASCII) && parts[0].allSatisfy(\.isNumber)
            && parts[1].allSatisfy(\.isASCII) && parts[1].allSatisfy(\.isNumber)
    }

    /// Accepts strictly external whole-disk BSD names (`disk1` through `disk999`).
    public static func isValidExternalWholeDiskBSDName(_ bsdName: String) -> Bool {
        guard bsdName.hasPrefix("disk") else { return false }
        let digits = bsdName.dropFirst(4)
        guard !digits.isEmpty,
              digits.allSatisfy(\.isASCII),
              digits.allSatisfy(\.isNumber),
              let diskNum = Int(digits), diskNum >= 1 else {
            return false
        }
        return true
    }

    /// Validates a managed mount point sits directly inside `/Volumes/<name>` with no traversal.
    public static func isValidManagedMountPoint(_ path: String) -> Bool {
        guard path.hasPrefix("/Volumes/") else { return false }
        let component = String(path.dropFirst("/Volumes/".count))
        guard !component.isEmpty,
              component != ".",
              component != "..",
              !component.contains("/"),
              !component.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else {
            return false
        }
        return true
    }

    /// Produces a safe ASCII directory & volume name for `/Volumes/<name>` and `volname=`.
    public static func sanitizeVolumeDirectoryName(_ raw: String) -> String {
        let allowed = raw.unicodeScalars.filter { scalar in
            let v = scalar.value
            return (v >= 0x30 && v <= 0x39) // 0-9
                || (v >= 0x41 && v <= 0x5A) // A-Z
                || (v >= 0x61 && v <= 0x7A) // a-z
                || v == 0x20 // space
                || v == 0x2D // -
                || v == 0x5F // _
                || v == 0x2E // .
        }
        let cleaned = String(String.UnicodeScalarView(allowed))
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .prefix(64)
        let result = String(cleaned)
        if result.isEmpty || result == "." || result == ".." {
            return "UnboundFS_Volume"
        }
        return result
    }

    /// Safely single-quotes an argument for POSIX `/bin/sh`.
    public static func posixSingleQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Builds the exact AppleScript invocation using `do shell script ... with administrator privileges`.
    public static func buildAppleScriptCommand(shellArgs: [String]) -> String {
        let shellCommand = shellArgs.map(posixSingleQuote).joined(separator: " ")
        let escapedForAppleScript = shellCommand
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "do shell script \"\(escapedForAppleScript)\" with administrator privileges"
    }

    // MARK: - Privileged Operations

    /// Runs strictly read-only (`O_RDONLY`) pre-mount inspection on a physical NTFS partition.
    public func inspectPhysicalPartition(bsdName: String) throws -> VolumeSafetyReport {
        guard Self.isValidExternalPartitionBSDName(bsdName) else {
            throw PhysicalMountCoordinatorError.invalidExternalPartitionName(bsdName)
        }
        try verifyRequiredTools(requireNTFS3G: false)

        let output = try runPrivilegedHelper(arguments: [
            "inspect",
            toolPaths.inspectBinaryPath,
            bsdName
        ])

        return try decodeReportJSON(from: output)
    }

    /// Inspects the physical NTFS partition strictly read-only, and ONLY if
    /// `verdict == .eligibleForReadWrite` (or `allowRecoverableV1Journal` is explicitly
    /// confirmed and the sole finding is `.recoverableJournalV1`), unmounts Apple's R/O
    /// mount and mounts Read/Write via OpenMacFUSE + `ntfs-3g 2026.11.30`.
    public func inspectAndRemountReadWrite(
        bsdName: String,
        volumeName: String,
        uid: UInt32,
        gid: UInt32,
        allowRecoverableV1Journal: Bool = false
    ) throws -> PhysicalRemountOutcome {
        guard Self.isValidExternalPartitionBSDName(bsdName) else {
            throw PhysicalMountCoordinatorError.invalidExternalPartitionName(bsdName)
        }
        try verifyRequiredTools(requireNTFS3G: true)

        let safeVolName = Self.sanitizeVolumeDirectoryName(volumeName)
        let action = allowRecoverableV1Journal ? "mount-rw-recover" : "mount-rw"
        let output = try runPrivilegedHelper(arguments: [
            action,
            toolPaths.inspectBinaryPath,
            toolPaths.ntfs3gBinaryPath,
            bsdName,
            safeVolName,
            String(uid),
            String(gid)
        ])

        return try Self.parseRemountHelperOutput(output)
    }

    /// Cleanly flushes and unmounts an active OpenMacFUSE Read/Write mount and restores
    /// macOS's built-in read-only mount for the partition.
    public func switchToReadOnly(bsdName: String, mountPoint: String) throws {
        guard Self.isValidExternalPartitionBSDName(bsdName) else {
            throw PhysicalMountCoordinatorError.invalidExternalPartitionName(bsdName)
        }
        guard Self.isValidManagedMountPoint(mountPoint) else {
            throw PhysicalMountCoordinatorError.invalidMountPoint(mountPoint)
        }
        try verifyRequiredTools(requireNTFS3G: false)

        _ = try runPrivilegedHelper(arguments: [
            "unmount-and-ro",
            bsdName,
            mountPoint
        ])
    }

    /// Cleanly flushes, unmounts an active OpenMacFUSE mount, removes its temporary
    /// `/Volumes/<name>` directory, and safely ejects the whole disk.
    public func safeEjectManagedMount(wholeDiskBSDName: String, mountPoint: String) throws {
        guard Self.isValidExternalWholeDiskBSDName(wholeDiskBSDName) else {
            throw PhysicalMountCoordinatorError.invalidExternalWholeDiskName(wholeDiskBSDName)
        }
        guard Self.isValidManagedMountPoint(mountPoint) else {
            throw PhysicalMountCoordinatorError.invalidMountPoint(mountPoint)
        }
        try verifyRequiredTools(requireNTFS3G: false)

        _ = try runPrivilegedHelper(arguments: [
            "safe-eject",
            wholeDiskBSDName,
            mountPoint
        ])
    }

    // MARK: - Output Parsing & Execution

    internal static func parseRemountHelperOutput(_ stdout: String) throws -> PhysicalRemountOutcome {
        let lines = stdout.components(separatedBy: .newlines)
        var resultMarker: String?
        var mountPoint: String?
        var jsonLines: [String] = []
        var capturingJSON = false

        for line in lines {
            if line.hasPrefix("UNBOUNDFS_RESULT=") {
                resultMarker = String(line.dropFirst("UNBOUNDFS_RESULT=".count)).trimmingCharacters(in: .whitespaces)
            } else if line.hasPrefix("UNBOUNDFS_MOUNT_POINT=") {
                mountPoint = String(line.dropFirst("UNBOUNDFS_MOUNT_POINT=".count)).trimmingCharacters(in: .whitespaces)
            } else if line == "UNBOUNDFS_REPORT_JSON_BEGIN" {
                capturingJSON = true
            } else if line == "UNBOUNDFS_REPORT_JSON_END" {
                capturingJSON = false
            } else if capturingJSON {
                jsonLines.append(line)
            }
        }

        let jsonString = jsonLines.joined(separator: "\n")
        guard !jsonString.isEmpty,
              let jsonData = jsonString.data(using: .utf8),
              let report = try? JSONDecoder().decode(VolumeSafetyReport.self, from: jsonData) else {
            throw PhysicalMountCoordinatorError.malformedHelperResponse(detail: "Missing or invalid VolumeSafetyReport JSON.")
        }

        switch resultMarker {
        case "BLOCKED":
            return .blockedBySafetyGate(report: report)
        case "MOUNTED_RW":
            guard let mountPoint, isValidManagedMountPoint(mountPoint) else {
                throw PhysicalMountCoordinatorError.malformedHelperResponse(detail: "Missing or invalid UNBOUNDFS_MOUNT_POINT.")
            }
            return .mountedReadWrite(mountPoint: mountPoint, report: report)
        default:
            throw PhysicalMountCoordinatorError.malformedHelperResponse(detail: "Unexpected UNBOUNDFS_RESULT '\(resultMarker ?? "<none>")'.")
        }
    }

    private func decodeReportJSON(from stdout: String) throws -> VolumeSafetyReport {
        let trimmed = stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = trimmed.data(using: .utf8),
              let report = try? JSONDecoder().decode(VolumeSafetyReport.self, from: data) else {
            throw PhysicalMountCoordinatorError.malformedHelperResponse(detail: "Invalid JSON returned by unboundfs-inspect.")
        }
        return report
    }

    private func verifyRequiredTools(requireNTFS3G: Bool) throws {
        guard verifyExecutables else { return }
        let fm = FileManager.default
        if !fm.isExecutableFile(atPath: toolPaths.helperScriptPath) {
            throw PhysicalMountCoordinatorError.missingBundledTool(path: toolPaths.helperScriptPath)
        }
        if !fm.isExecutableFile(atPath: toolPaths.inspectBinaryPath) {
            throw PhysicalMountCoordinatorError.missingBundledTool(path: toolPaths.inspectBinaryPath)
        }
        if requireNTFS3G && !fm.isExecutableFile(atPath: toolPaths.ntfs3gBinaryPath) {
            throw PhysicalMountCoordinatorError.missingBundledTool(path: toolPaths.ntfs3gBinaryPath)
        }
    }

    private func runPrivilegedHelper(arguments: [String]) throws -> String {
        let shellArgs = ["/bin/bash", toolPaths.helperScriptPath] + arguments
        let script = Self.buildAppleScriptCommand(shellArgs: shellArgs)

        let result = try processRunner.run(
            executablePath: toolPaths.osascriptPath,
            arguments: ["-e", script],
            environment: [:]
        )

        if result.exitCode != 0 {
            if result.stderr.contains("-128") || result.stderr.localizedCaseInsensitiveContains("User canceled") {
                throw PhysicalMountCoordinatorError.authorizationCancelled
            }
            throw PhysicalMountCoordinatorError.helperFailed(exitCode: result.exitCode, message: result.stderr)
        }

        return result.stdout
    }
}
