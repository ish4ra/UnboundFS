// SPDX-License-Identifier: GPL-2.0-or-later

import Dispatch
import Foundation
import NTFSVolumeInspector
import UnboundFSCore

/// Result of running an external mount/unmount process.
public struct ProcessResult: Sendable, Equatable {
    public let exitCode: Int32
    public let stdout: String
    public let stderr: String

    public init(exitCode: Int32, stdout: String = "", stderr: String = "") {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
    }
}

/// Abstraction over external process execution so safety invariants can be
/// exhaustively unit-tested without invoking real mount commands.
public protocol ProcessRunning: Sendable {
    func run(
        executablePath: String,
        arguments: [String],
        environment: [String: String]
    ) throws -> ProcessResult
}

private final class LockedDataBox: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = Data()

    func set(_ data: Data) {
        lock.lock()
        storage = data
        lock.unlock()
    }

    func get() -> Data {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}

/// Default `ProcessRunning` implementation backed by `Foundation.Process`.
public struct SystemProcessRunner: ProcessRunning {
    public init() {}

    public func run(
        executablePath: String,
        arguments: [String],
        environment: [String: String]
    ) throws -> ProcessResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments

        if !environment.isEmpty {
            var merged = ProcessInfo.processInfo.environment
            for (key, value) in environment {
                merged[key] = value
            }
            process.environment = merged
        }

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        try process.run()

        // Drain stdout and stderr concurrently BEFORE waitUntilExit() so subprocesses
        // emitting > 64 KB (e.g. `ps -axo args` when many apps/browser tabs are open)
        // never fill the POSIX pipe buffer and deadlock the parent process.
        let stdoutBox = LockedDataBox()
        let stderrBox = LockedDataBox()
        let group = DispatchGroup()
        let queue = DispatchQueue.global(qos: .userInitiated)

        group.enter()
        queue.async {
            stdoutBox.set(stdoutPipe.fileHandleForReading.readDataToEndOfFile())
            group.leave()
        }

        group.enter()
        queue.async {
            stderrBox.set(stderrPipe.fileHandleForReading.readDataToEndOfFile())
            group.leave()
        }

        group.wait()
        process.waitUntilExit()

        return ProcessResult(
            exitCode: process.terminationStatus,
            stdout: String(decoding: stdoutBox.get(), as: UTF8.self),
            stderr: String(decoding: stderrBox.get(), as: UTF8.self)
        )
    }
}

/// Errors raised by `OpenMacFUSEBackend`.
public enum OpenMacFUSEBackendError: Error, Equatable, CustomStringConvertible {
    case mountRefused(reasons: [SafetyReason])
    case physicalDeviceBlocked(path: String)
    case experimentalWriteBlocked
    case invalidPath(detail: String)
    case binaryNotExecutable(path: String)
    case mountFailed(exitCode: Int32, stderr: String)
    case unmountFailed(exitCode: Int32, stderr: String)

    public var description: String {
        switch self {
        case .mountRefused(let reasons):
            let codes = reasons.map { $0.code.rawValue }.joined(separator: ", ")
            return "Mount refused by pre-mount safety gate (\(codes))."
        case .physicalDeviceBlocked(let path):
            return "Physical block device '\(path)' is blocked in disposable-image mode."
        case .experimentalWriteBlocked:
            return "Read/write mounting is disabled in Phase 2b (read-only spike guardrail)."
        case .invalidPath(let detail):
            return "Invalid path argument: \(detail)"
        case .binaryNotExecutable(let path):
            return "Required binary is missing or not executable: \(path)"
        case .mountFailed(let exitCode, let stderr):
            return "OpenMacFUSE ntfs-3g mount failed with exit code \(exitCode): \(stderr)"
        case .unmountFailed(let exitCode, let stderr):
            return "Unmount failed with exit code \(exitCode): \(stderr)"
        }
    }
}

/// Configuration for the `OpenMacFUSE` (MIT) + `ntfs-3g` (`GPL-2.0-or-later`) backend.
public struct OpenMacFUSEConfiguration: Sendable, Equatable {
    public let ntfs3gBinaryPath: String
    public let umountBinaryPath: String
    /// Guardrail preventing accidental physical block device access during Phase 2b spikes.
    public let allowPhysicalDevices: Bool
    /// Guardrail locking Phase 2b to strictly read-only mounts until Phase 3 validation.
    public let allowExperimentalWrites: Bool
    /// Normalizes filenames to Unicode NFC via `openmacfuse_nfc=1`.
    public let enableNFCNormalization: Bool
    /// Uses case-insensitive lookups matching NTFS semantics (`openmacfuse_case=insensitive`).
    public let caseInsensitive: Bool
    /// Optional explicit volume display name (defaults to volume label from safety report).
    public let volumeNameOverride: String?
    /// Optional POSIX UID for mounted files (used when mounting physical drives as root).
    public let mountUID: UInt32?
    /// Optional POSIX GID for mounted files (used when mounting physical drives as root).
    public let mountGID: UInt32?
    /// Optional OpenMacFUSE environment variables (e.g., `OPENMACFUSE_TRANSPORT`, `OPENMACFUSE_LOG`).
    public let environment: [String: String]

    public init(
        ntfs3gBinaryPath: String,
        umountBinaryPath: String = "/sbin/umount",
        allowPhysicalDevices: Bool = false,
        allowExperimentalWrites: Bool = false,
        enableNFCNormalization: Bool = true,
        caseInsensitive: Bool = true,
        volumeNameOverride: String? = nil,
        mountUID: UInt32? = nil,
        mountGID: UInt32? = nil,
        environment: [String: String] = [:]
    ) {
        self.ntfs3gBinaryPath = ntfs3gBinaryPath
        self.umountBinaryPath = umountBinaryPath
        self.allowPhysicalDevices = allowPhysicalDevices
        self.allowExperimentalWrites = allowExperimentalWrites
        self.enableNFCNormalization = enableNFCNormalization
        self.caseInsensitive = caseInsensitive
        self.volumeNameOverride = volumeNameOverride
        self.mountUID = mountUID
        self.mountGID = mountGID
        self.environment = environment
    }
}

/// Mount backend backed by statically linked `OpenMacFUSE` (in-process NFSv4.0 FUSE 2.x)
/// and `ntfs-3g 2026.11.30`.
///
/// Enforces `VolumeSafetyReport` verdicts and `MountPolicy` guardrails before
/// invoking `ntfs-3g`.
public struct OpenMacFUSEBackend: MountBackend {
    public let kind: MountBackendKind = .openMacFUSE
    public var supportsReadWrite: Bool { configuration.allowExperimentalWrites }

    public let configuration: OpenMacFUSEConfiguration
    private let processRunner: any ProcessRunning
    private let verifyExecutables: Bool

    public init(
        configuration: OpenMacFUSEConfiguration,
        processRunner: any ProcessRunning = SystemProcessRunner(),
        verifyExecutables: Bool = true
    ) {
        self.configuration = configuration
        self.processRunner = processRunner
        self.verifyExecutables = verifyExecutables
    }

    /// Validates all safety gates and builds the exact `ntfs-3g` CLI argument vector.
    public func buildMountArguments(
        deviceOrImagePath: String,
        mountPoint: String,
        policy: MountPolicy,
        report: VolumeSafetyReport
    ) throws -> (mode: MountMode, arguments: [String]) {
        try validatePath(deviceOrImagePath, label: "deviceOrImagePath")
        try validatePath(mountPoint, label: "mountPoint")

        if !configuration.allowPhysicalDevices && Self.isPhysicalDevicePath(deviceOrImagePath) {
            throw OpenMacFUSEBackendError.physicalDeviceBlocked(path: deviceOrImagePath)
        }

        guard let effectiveMode = policy.resolvedMountMode(for: report) else {
            throw OpenMacFUSEBackendError.mountRefused(reasons: report.reasons)
        }

        if effectiveMode == .readWrite && !configuration.allowExperimentalWrites {
            throw OpenMacFUSEBackendError.experimentalWriteBlocked
        }

        var options: [String] = []
        switch effectiveMode {
        case .readOnly:
            options.append("ro")
        case .readWrite:
            options.append("rw")
            // Always disallow Windows-invalid filenames when write mode is enabled.
            options.append("windows_names")
        }

        options.append("noatime")
        if let uid = configuration.mountUID {
            options.append("uid=\(uid)")
        }
        if let gid = configuration.mountGID {
            options.append("gid=\(gid)")
        }
        options.append(configuration.enableNFCNormalization ? "openmacfuse_nfc=1" : "openmacfuse_nfc=0")
        options.append(configuration.caseInsensitive ? "openmacfuse_case=insensitive" : "openmacfuse_case=sensitive")

        if let rawName = configuration.volumeNameOverride ?? report.metadata?.volumeLabel {
            let sanitized = Self.sanitizeVolumeName(rawName)
            if !sanitized.isEmpty {
                options.append("volname=\(sanitized)")
            }
        }

        let arguments = [
            "-o",
            options.joined(separator: ","),
            deviceOrImagePath,
            mountPoint
        ]

        return (effectiveMode, arguments)
    }

    public func mount(
        deviceOrImagePath: String,
        mountPoint: String,
        policy: MountPolicy,
        report: VolumeSafetyReport
    ) throws {
        let (_, arguments) = try buildMountArguments(
            deviceOrImagePath: deviceOrImagePath,
            mountPoint: mountPoint,
            policy: policy,
            report: report
        )

        if verifyExecutables && !FileManager.default.isExecutableFile(atPath: configuration.ntfs3gBinaryPath) {
            throw OpenMacFUSEBackendError.binaryNotExecutable(path: configuration.ntfs3gBinaryPath)
        }

        let result = try processRunner.run(
            executablePath: configuration.ntfs3gBinaryPath,
            arguments: arguments,
            environment: configuration.environment
        )

        guard result.exitCode == 0 else {
            throw OpenMacFUSEBackendError.mountFailed(exitCode: result.exitCode, stderr: result.stderr)
        }
    }

    public func unmount(mountPoint: String) throws {
        try validatePath(mountPoint, label: "mountPoint")

        if verifyExecutables && !FileManager.default.isExecutableFile(atPath: configuration.umountBinaryPath) {
            throw OpenMacFUSEBackendError.binaryNotExecutable(path: configuration.umountBinaryPath)
        }

        let result = try processRunner.run(
            executablePath: configuration.umountBinaryPath,
            arguments: [mountPoint],
            environment: [:]
        )

        guard result.exitCode == 0 else {
            throw OpenMacFUSEBackendError.unmountFailed(exitCode: result.exitCode, stderr: result.stderr)
        }
    }

    // MARK: - Helpers

    internal static func isPhysicalDevicePath(_ path: String) -> Bool {
        let normalized = path.trimmingCharacters(in: .whitespacesAndNewlines)
        return normalized.hasPrefix("/dev/disk")
            || normalized.hasPrefix("/dev/rdisk")
            || normalized.hasPrefix("/dev/sd")
            || normalized.hasPrefix("/dev/nvme")
    }

    internal static func sanitizeVolumeName(_ raw: String) -> String {
        // Disallow commas (FUSE option separator), slashes, and control characters.
        let filtered = raw.unicodeScalars.filter { scalar in
            scalar.value >= 0x20 && scalar != "," && scalar != "/" && scalar != "\u{7F}"
        }
        return String(String.UnicodeScalarView(filtered)).trimmingCharacters(in: .whitespaces)
    }

    private func validatePath(_ path: String, label: String) throws {
        if path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw OpenMacFUSEBackendError.invalidPath(detail: "\(label) must not be empty")
        }
        if path.unicodeScalars.contains(where: { $0.value < 0x20 }) {
            throw OpenMacFUSEBackendError.invalidPath(detail: "\(label) contains control characters")
        }
    }
}
