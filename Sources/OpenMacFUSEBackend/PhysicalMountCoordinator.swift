// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation
import UnboundFSCore

/// Result of attempting an explicit user-authorized physical NTFS Read/Write remount.
public enum PhysicalRemountOutcome: Sendable, Equatable {
    case mountedReadWrite(mountPoint: String, report: VolumeSafetyReport)
    case blockedBySafetyGate(report: VolumeSafetyReport)
}

/// Status of the optional 1-time root-locked passwordless helper installation.
public enum PasswordlessHelperStatus: Sendable, Equatable {
    /// Not installed or sudoers rule is inactive (each action prompts for admin password).
    case notInstalled
    /// Installed under `/usr/local/libexec/unboundfs` and matches the current app bundle's SHA-256 fingerprint.
    case installedAndCurrent
    /// Installed previously, but the app bundle was updated with newer helpers and needs a 1-time refresh.
    case outdated
}

/// Errors raised by `PhysicalMountCoordinator` when validating inputs or invoking
/// macOS administrator authorization.
public enum PhysicalMountCoordinatorError: Error, Equatable, CustomStringConvertible {
    case invalidExternalPartitionName(String)
    case invalidExternalWholeDiskName(String)
    case invalidMountPoint(String)
    case invalidUsername(String)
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
        case .invalidUsername(let user):
            return "Refused invalid macOS username '\(user)'."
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
    public let passwordlessSetupScriptPath: String
    public let inspectBinaryPath: String
    public let ntfs3gBinaryPath: String
    public let osascriptPath: String
    public let sudoPath: String
    public let installedHelperDir: String

    public init(
        helperScriptPath: String,
        passwordlessSetupScriptPath: String? = nil,
        inspectBinaryPath: String,
        ntfs3gBinaryPath: String,
        osascriptPath: String = "/usr/bin/osascript",
        sudoPath: String = "/usr/bin/sudo",
        installedHelperDir: String = "/usr/local/libexec/unboundfs"
    ) {
        self.helperScriptPath = helperScriptPath
        if let passwordlessSetupScriptPath {
            self.passwordlessSetupScriptPath = passwordlessSetupScriptPath
        } else {
            let dir = URL(fileURLWithPath: helperScriptPath).deletingLastPathComponent()
            self.passwordlessSetupScriptPath = dir.appendingPathComponent("unboundfs-passwordless-setup.sh").path
        }
        self.inspectBinaryPath = inspectBinaryPath
        self.ntfs3gBinaryPath = ntfs3gBinaryPath
        self.osascriptPath = osascriptPath
        self.sudoPath = sudoPath
        self.installedHelperDir = installedHelperDir
    }

    public var installedHelperScriptPath: String {
        URL(fileURLWithPath: installedHelperDir).appendingPathComponent("unboundfs-privileged-mount.sh").path
    }

    public var installedInspectBinaryPath: String {
        URL(fileURLWithPath: installedHelperDir).appendingPathComponent("unboundfs-inspect").path
    }

    public var installedNTFS3GBinaryPath: String {
        URL(fileURLWithPath: installedHelperDir).appendingPathComponent("ntfs-3g").path
    }

    public var installedFingerprintPath: String {
        URL(fileURLWithPath: installedHelperDir).appendingPathComponent("helper.fingerprint").path
    }

    public var installedHelperVersionPath: String {
        URL(fileURLWithPath: installedHelperDir).appendingPathComponent("helper.version").path
    }

    /// Resolves bundled helpers inside `UnboundFS.app/Contents/Resources/bin/`.
    public static func fromAppBundle(_ bundle: Bundle = .main) -> PrivilegedToolPaths? {
        guard let resourceURL = bundle.resourceURL else { return nil }
        let binDir = resourceURL.appendingPathComponent("bin", isDirectory: true)
        return PrivilegedToolPaths(
            helperScriptPath: binDir.appendingPathComponent("unboundfs-privileged-mount.sh").path,
            passwordlessSetupScriptPath: binDir.appendingPathComponent("unboundfs-passwordless-setup.sh").path,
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
        let rawCleaned = String(String.UnicodeScalarView(allowed))
            .split(whereSeparator: { $0 == " " })
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .prefix(64)
        let result = String(rawCleaned)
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

    /// Best-effort cleanup of a dead OpenMacFUSE mount stub after a drive was physically
    /// unplugged without Safe Eject (`/dev/<bsdName>` no longer exists). Only executes when
    /// Passwordless Mode is active so it never interrupts the user with a password dialog.
    public func cleanupStaleMountIfPasswordless(bsdName: String, mountPoint: String) {
        guard Self.isValidExternalPartitionBSDName(bsdName),
              Self.isValidManagedMountPoint(mountPoint),
              passwordlessHelperStatus() == .installedAndCurrent else {
            return
        }
        _ = try? processRunner.run(
            executablePath: toolPaths.sudoPath,
            arguments: ["-n", toolPaths.installedHelperScriptPath, "cleanup-stale", bsdName, mountPoint],
            environment: [:]
        )
    }

    /// Best-effort sweep of dead loopback NFS mounts under `/Volumes/` whose owning `ntfs-3g`
    /// server process has already exited (e.g. after a USB yank + watchdog exit). Only runs
    /// silently when Passwordless Mode is active.
    public func cleanupOrphanedMountsIfPasswordless() {
        guard passwordlessHelperStatus() == .installedAndCurrent else {
            return
        }
        _ = try? processRunner.run(
            executablePath: toolPaths.sudoPath,
            arguments: ["-n", toolPaths.installedHelperScriptPath, "cleanup-orphans"],
            environment: [:]
        )
    }

    /// Accepts strict POSIX usernames (`[A-Za-z0-9._-]+`, 1–64 chars).
    public static func isValidUsername(_ username: String) -> Bool {
        guard !username.isEmpty, username.count <= 64 else { return false }
        return username.unicodeScalars.allSatisfy { scalar in
            let v = scalar.value
            return (v >= 0x30 && v <= 0x39) // 0-9
                || (v >= 0x41 && v <= 0x5A) // A-Z
                || (v >= 0x61 && v <= 0x7A) // a-z
                || v == 0x2E // .
                || v == 0x5F // _
                || v == 0x2D // -
        }
    }

    /// Explicit schema version for the root-locked passwordless helper installed under
    /// `/usr/local/libexec/unboundfs/`. Only incremented when the privileged script protocol
    /// or bundled `ntfs-3g` changes in a way requiring a helper refresh — so regular app
    /// updates never prompt the user for their Mac password again.
    public static let helperSchemaVersion = "v4"

    /// Computes a deterministic 64-character SHA-256 fingerprint across the three bundled
    /// privileged helper files.
    public func computeBundleHelperFingerprint() -> String? {
        guard let hScript = try? PureSHA256.hexDigest(ofFileAt: toolPaths.helperScriptPath),
              let hInspect = try? PureSHA256.hexDigest(ofFileAt: toolPaths.inspectBinaryPath),
              let hNTFS3G = try? PureSHA256.hexDigest(ofFileAt: toolPaths.ntfs3gBinaryPath) else {
            return nil
        }
        return PureSHA256.hexDigest(of: Data("\(hScript):\(hInspect):\(hNTFS3G)".utf8))
    }

    /// Probes whether the root-locked passwordless helper is installed, authorized via
    /// `/etc/sudoers.d/unboundfs` (`sudo -n`), and matches `helperSchemaVersion`.
    public func passwordlessHelperStatus() -> PasswordlessHelperStatus {
        let fm = FileManager.default
        guard fm.isExecutableFile(atPath: toolPaths.installedHelperScriptPath),
              fm.isExecutableFile(atPath: toolPaths.installedInspectBinaryPath),
              fm.isExecutableFile(atPath: toolPaths.installedNTFS3GBinaryPath) else {
            return .notInstalled
        }

        // Verify passwordless sudo -n is genuinely active via the read-only `version` probe.
        guard let probe = try? processRunner.run(
            executablePath: toolPaths.sudoPath,
            arguments: ["-n", toolPaths.installedHelperScriptPath, "version"],
            environment: [:]
        ), probe.exitCode == 0, probe.stdout.contains("UNBOUNDFS_HELPER_OK") else {
            return .notInstalled
        }

        guard let installedVer = try? String(contentsOfFile: toolPaths.installedHelperVersionPath, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !installedVer.isEmpty,
              installedVer == Self.helperSchemaVersion else {
            return .outdated
        }

        return .installedAndCurrent
    }

    /// Installs (or refreshes) the root-locked passwordless helper under `/usr/local/libexec/unboundfs`
    /// and a strictly scoped, `visudo`-validated `/etc/sudoers.d/unboundfs` rule via a single
    /// macOS administrator prompt.
    public func installPasswordlessHelper(forUsername username: String = ProcessInfo.processInfo.userName) throws {
        guard Self.isValidUsername(username) else {
            throw PhysicalMountCoordinatorError.invalidUsername(username)
        }
        if verifyExecutables {
            let fm = FileManager.default
            if !fm.isExecutableFile(atPath: toolPaths.passwordlessSetupScriptPath) {
                throw PhysicalMountCoordinatorError.missingBundledTool(path: toolPaths.passwordlessSetupScriptPath)
            }
            try verifyRequiredTools(requireNTFS3G: true)
        }

        let bundleBinDir = URL(fileURLWithPath: toolPaths.helperScriptPath).deletingLastPathComponent().path
        _ = try runViaAppleScriptAdmin(shellArgs: [
            "/bin/bash",
            toolPaths.passwordlessSetupScriptPath,
            "install",
            bundleBinDir,
            username,
            Self.helperSchemaVersion
        ])
    }

    /// Cleanly removes `/etc/sudoers.d/unboundfs` and `/usr/local/libexec/unboundfs` via macOS
    /// administrator authorization, restoring per-action password prompts.
    public func uninstallPasswordlessHelper() throws {
        if verifyExecutables {
            let fm = FileManager.default
            if !fm.isExecutableFile(atPath: toolPaths.passwordlessSetupScriptPath) {
                throw PhysicalMountCoordinatorError.missingBundledTool(path: toolPaths.passwordlessSetupScriptPath)
            }
        }
        _ = try runViaAppleScriptAdmin(shellArgs: [
            "/bin/bash",
            toolPaths.passwordlessSetupScriptPath,
            "uninstall"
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
        // Fast path: if the root-locked passwordless helper is installed and matches this
        // app bundle's SHA-256 fingerprint, invoke it directly via `sudo -n` with zero prompts.
        if passwordlessHelperStatus() == .installedAndCurrent {
            let rewrittenArgs = arguments.map { arg -> String in
                if arg == toolPaths.inspectBinaryPath {
                    return toolPaths.installedInspectBinaryPath
                }
                if arg == toolPaths.ntfs3gBinaryPath {
                    return toolPaths.installedNTFS3GBinaryPath
                }
                return arg
            }

            let sudoResult = try processRunner.run(
                executablePath: toolPaths.sudoPath,
                arguments: ["-n", toolPaths.installedHelperScriptPath] + rewrittenArgs,
                environment: [:]
            )

            if sudoResult.exitCode == 0 {
                return sudoResult.stdout
            }

            let sudoNeedsPassword = sudoResult.stderr.localizedCaseInsensitiveContains("a password is required")
                || sudoResult.stderr.localizedCaseInsensitiveContains("no tty present")
            if !sudoNeedsPassword {
                throw PhysicalMountCoordinatorError.helperFailed(exitCode: sudoResult.exitCode, message: sudoResult.stderr)
            }
        }

        return try runViaAppleScriptAdmin(shellArgs: ["/bin/bash", toolPaths.helperScriptPath] + arguments)
    }

    private func runViaAppleScriptAdmin(shellArgs: [String]) throws -> String {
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
