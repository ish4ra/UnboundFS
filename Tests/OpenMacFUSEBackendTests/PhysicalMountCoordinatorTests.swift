// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation
import XCTest
@testable import OpenMacFUSEBackend
import UnboundFSCore

private final class CoordinatorMockRunner: ProcessRunning, @unchecked Sendable {
    var lastExecutable: String?
    var lastArguments: [String] = []
    var recordedCalls: [(executable: String, arguments: [String])] = []
    var nextResult = ProcessResult(exitCode: 0)
    var handler: ((String, [String]) -> ProcessResult)?

    func run(
        executablePath: String,
        arguments: [String],
        environment: [String: String]
    ) throws -> ProcessResult {
        lastExecutable = executablePath
        lastArguments = arguments
        recordedCalls.append((executablePath, arguments))
        if let handler {
            return handler(executablePath, arguments)
        }
        return nextResult
    }
}

final class PhysicalMountCoordinatorTests: XCTestCase {
    private let samplePaths = PrivilegedToolPaths(
        helperScriptPath: "/Applications/UnboundFS.app/Contents/Resources/bin/unboundfs-privileged-mount.sh",
        inspectBinaryPath: "/Applications/UnboundFS.app/Contents/Resources/bin/unboundfs-inspect",
        ntfs3gBinaryPath: "/Applications/UnboundFS.app/Contents/Resources/bin/ntfs-3g"
    )

    func testPartitionBSDValidationRejectsInternalDisk0AndShellInjection() {
        XCTAssertTrue(PhysicalMountCoordinator.isValidExternalPartitionBSDName("disk4s1"))
        XCTAssertTrue(PhysicalMountCoordinator.isValidExternalPartitionBSDName("disk12s2"))

        // Internal system disk (disk0*) must always be rejected
        XCTAssertFalse(PhysicalMountCoordinator.isValidExternalPartitionBSDName("disk0s1"))
        XCTAssertFalse(PhysicalMountCoordinator.isValidExternalPartitionBSDName("disk0s4"))
        // Whole disk without slice, traversal, or shell metacharacters must be rejected
        XCTAssertFalse(PhysicalMountCoordinator.isValidExternalPartitionBSDName("disk4"))
        XCTAssertFalse(PhysicalMountCoordinator.isValidExternalPartitionBSDName("disk4s0"))
        XCTAssertFalse(PhysicalMountCoordinator.isValidExternalPartitionBSDName("disk4s1; rm -rf /"))
        XCTAssertFalse(PhysicalMountCoordinator.isValidExternalPartitionBSDName("../disk4s1"))
        XCTAssertFalse(PhysicalMountCoordinator.isValidExternalPartitionBSDName(""))
    }

    func testWholeDiskBSDValidationAndMountPointValidation() {
        XCTAssertTrue(PhysicalMountCoordinator.isValidExternalWholeDiskBSDName("disk4"))
        XCTAssertFalse(PhysicalMountCoordinator.isValidExternalWholeDiskBSDName("disk0"))
        XCTAssertFalse(PhysicalMountCoordinator.isValidExternalWholeDiskBSDName("disk4s1"))

        XCTAssertTrue(PhysicalMountCoordinator.isValidManagedMountPoint("/Volumes/WINDOWS_SSD"))
        XCTAssertFalse(PhysicalMountCoordinator.isValidManagedMountPoint("/Volumes/.."))
        XCTAssertFalse(PhysicalMountCoordinator.isValidManagedMountPoint("/Volumes/a/b"))
        XCTAssertFalse(PhysicalMountCoordinator.isValidManagedMountPoint("/tmp/not-volumes"))
    }

    func testVolumeDirectoryNameSanitization() {
        XCTAssertEqual(PhysicalMountCoordinator.sanitizeVolumeDirectoryName("My Drive 1"), "My Drive 1")
        XCTAssertEqual(PhysicalMountCoordinator.sanitizeVolumeDirectoryName("Bad/Name;rm'"), "BadNamerm")
        XCTAssertEqual(PhysicalMountCoordinator.sanitizeVolumeDirectoryName(".."), "UnboundFS_Volume")
        XCTAssertEqual(PhysicalMountCoordinator.sanitizeVolumeDirectoryName("   "), "UnboundFS_Volume")
    }

    func testMountRWThrowsOnDisk0BeforeInvokingOsascript() {
        let runner = CoordinatorMockRunner()
        let coordinator = PhysicalMountCoordinator(
            toolPaths: samplePaths,
            processRunner: runner,
            verifyExecutables: false
        )

        XCTAssertThrowsError(try coordinator.inspectAndRemountReadWrite(
            bsdName: "disk0s4",
            volumeName: "BOOTCAMP",
            uid: 501,
            gid: 20
        )) { error in
            XCTAssertEqual(error as? PhysicalMountCoordinatorError, .invalidExternalPartitionName("disk0s4"))
        }
        XCTAssertNil(runner.lastExecutable)
    }

    func testMountRWParsesMountedOutcomeAndBlockedOutcome() throws {
        let cleanReport = VolumeSafetyReport(
            targetPath: "/dev/rdisk4s1",
            imageSizeBytes: 500_000_000_000,
            filesystem: .ntfs,
            verdict: .eligibleForReadWrite,
            reasons: [],
            metadata: nil
        )
        let cleanJSON = String(decoding: try JSONEncoder().encode(cleanReport), as: UTF8.self)

        let runner = CoordinatorMockRunner()
        runner.nextResult = ProcessResult(
            exitCode: 0,
            stdout: """
            UNBOUNDFS_RESULT=MOUNTED_RW
            UNBOUNDFS_MOUNT_POINT=/Volumes/WINDOWS_SSD
            UNBOUNDFS_REPORT_JSON_BEGIN
            \(cleanJSON)
            UNBOUNDFS_REPORT_JSON_END
            """
        )

        let coordinator = PhysicalMountCoordinator(
            toolPaths: samplePaths,
            processRunner: runner,
            verifyExecutables: false
        )

        let mounted = try coordinator.inspectAndRemountReadWrite(
            bsdName: "disk4s1",
            volumeName: "WINDOWS_SSD",
            uid: 501,
            gid: 20
        )
        XCTAssertEqual(mounted, .mountedReadWrite(mountPoint: "/Volumes/WINDOWS_SSD", report: cleanReport))
        XCTAssertEqual(runner.lastExecutable, "/usr/bin/osascript")

        // Blocked by Fast Startup safety gate
        let blockedReport = VolumeSafetyReport(
            targetPath: "/dev/rdisk4s1",
            imageSizeBytes: 500_000_000_000,
            filesystem: .ntfs,
            verdict: .forcedReadOnly,
            reasons: [SafetyReason(code: .windowsHibernated, summary: "Fast Startup", remediation: "Shut down Windows")],
            metadata: nil
        )
        let blockedJSON = String(decoding: try JSONEncoder().encode(blockedReport), as: UTF8.self)
        runner.nextResult = ProcessResult(
            exitCode: 0,
            stdout: """
            UNBOUNDFS_RESULT=BLOCKED
            UNBOUNDFS_REPORT_JSON_BEGIN
            \(blockedJSON)
            UNBOUNDFS_REPORT_JSON_END
            """
        )

        let blocked = try coordinator.inspectAndRemountReadWrite(
            bsdName: "disk4s1",
            volumeName: "WINDOWS_SSD",
            uid: 501,
            gid: 20
        )
        XCTAssertEqual(blocked, .blockedBySafetyGate(report: blockedReport))
    }

    func testAuthorizationCancelTranslatesToTypedError() {
        let runner = CoordinatorMockRunner()
        runner.nextResult = ProcessResult(exitCode: 1, stderr: "execution error: User canceled. (-128)")
        let coordinator = PhysicalMountCoordinator(
            toolPaths: samplePaths,
            processRunner: runner,
            verifyExecutables: false
        )

        XCTAssertThrowsError(try coordinator.inspectPhysicalPartition(bsdName: "disk4s1")) { error in
            XCTAssertEqual(error as? PhysicalMountCoordinatorError, .authorizationCancelled)
        }
    }

    func testUsernameValidationRejectsUnsafeCharacters() {
        XCTAssertTrue(PhysicalMountCoordinator.isValidUsername("ishara"))
        XCTAssertTrue(PhysicalMountCoordinator.isValidUsername("ishara.lakshan_01"))
        XCTAssertFalse(PhysicalMountCoordinator.isValidUsername(""))
        XCTAssertFalse(PhysicalMountCoordinator.isValidUsername("ishara;rm -rf /"))
        XCTAssertFalse(PhysicalMountCoordinator.isValidUsername("ishara ALL=(ALL) NOPASSWD: ALL"))
        XCTAssertFalse(PhysicalMountCoordinator.isValidUsername("../root"))
    }

    func testPasswordlessHelperStatusAndSudoFastPathAndFallback() throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("unboundfs-pwless-test-\(UUID().uuidString)")
        let bundleBin = tempRoot.appendingPathComponent("bundle-bin")
        let installedBin = tempRoot.appendingPathComponent("installed-bin")
        try fm.createDirectory(at: bundleBin, withIntermediateDirectories: true)
        try fm.createDirectory(at: installedBin, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        func writeExecutable(_ url: URL, contents: String) throws {
            try Data(contents.utf8).write(to: url)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }

        let bScript = bundleBin.appendingPathComponent("unboundfs-privileged-mount.sh")
        let bSetup = bundleBin.appendingPathComponent("unboundfs-passwordless-setup.sh")
        let bInspect = bundleBin.appendingPathComponent("unboundfs-inspect")
        let bNTFS = bundleBin.appendingPathComponent("ntfs-3g")
        try writeExecutable(bScript, contents: "#!/bin/bash\necho helper-v1\n")
        try writeExecutable(bSetup, contents: "#!/bin/bash\necho setup-v1\n")
        try writeExecutable(bInspect, contents: "inspect-bin-v1")
        try writeExecutable(bNTFS, contents: "ntfs3g-bin-v1")

        let paths = PrivilegedToolPaths(
            helperScriptPath: bScript.path,
            passwordlessSetupScriptPath: bSetup.path,
            inspectBinaryPath: bInspect.path,
            ntfs3gBinaryPath: bNTFS.path,
            installedHelperDir: installedBin.path
        )

        let runner = CoordinatorMockRunner()
        let coordinator = PhysicalMountCoordinator(toolPaths: paths, processRunner: runner, verifyExecutables: true)

        // 1. Not installed yet
        XCTAssertEqual(coordinator.passwordlessHelperStatus(), .notInstalled)

        // 2. Compute deterministic 64-hex SHA-256 fingerprint
        let fp = try XCTUnwrap(coordinator.computeBundleHelperFingerprint())
        XCTAssertEqual(fp.count, 64)

        // 3. Install matching mock files into installedBin
        try writeExecutable(installedBin.appendingPathComponent("unboundfs-privileged-mount.sh"), contents: "#!/bin/bash\necho helper-v1\n")
        try writeExecutable(installedBin.appendingPathComponent("unboundfs-inspect"), contents: "inspect-bin-v1")
        try writeExecutable(installedBin.appendingPathComponent("ntfs-3g"), contents: "ntfs3g-bin-v1")

        // Probe succeeds, but helper.version file missing -> .outdated
        runner.handler = { exe, args in
            if exe == "/usr/bin/sudo" && args.last == "version" {
                return ProcessResult(exitCode: 0, stdout: "UNBOUNDFS_HELPER_OK\n")
            }
            return ProcessResult(exitCode: 1, stderr: "unexpected")
        }
        XCTAssertEqual(coordinator.passwordlessHelperStatus(), .outdated)

        // Write matching helper schema version -> .installedAndCurrent
        try "\(PhysicalMountCoordinator.helperSchemaVersion)\n".write(
            toFile: paths.installedHelperVersionPath,
            atomically: true,
            encoding: .utf8
        )
        XCTAssertEqual(coordinator.passwordlessHelperStatus(), .installedAndCurrent)

        // 4. Mount R/W routes via `/usr/bin/sudo -n` and NEVER invokes osascript
        let cleanReport = VolumeSafetyReport(
            targetPath: "/dev/rdisk4s1",
            imageSizeBytes: 16_000_000_000,
            filesystem: .ntfs,
            verdict: .eligibleForReadWrite,
            reasons: [],
            metadata: nil
        )
        let cleanJSON = String(decoding: try JSONEncoder().encode(cleanReport), as: UTF8.self)

        runner.recordedCalls.removeAll()
        runner.handler = { exe, args in
            if exe == "/usr/bin/sudo" && args.last == "version" {
                return ProcessResult(exitCode: 0, stdout: "UNBOUNDFS_HELPER_OK\n")
            }
            if exe == "/usr/bin/sudo" && args.contains("mount-rw") {
                return ProcessResult(
                    exitCode: 0,
                    stdout: """
                    UNBOUNDFS_RESULT=MOUNTED_RW
                    UNBOUNDFS_MOUNT_POINT=/Volumes/ESD-ISO
                    UNBOUNDFS_REPORT_JSON_BEGIN
                    \(cleanJSON)
                    UNBOUNDFS_REPORT_JSON_END
                    """
                )
            }
            return ProcessResult(exitCode: 1, stderr: "unexpected call: \(exe) \(args)")
        }

        let mounted = try coordinator.inspectAndRemountReadWrite(
            bsdName: "disk4s1",
            volumeName: "ESD-ISO",
            uid: 501,
            gid: 20
        )
        XCTAssertEqual(mounted, .mountedReadWrite(mountPoint: "/Volumes/ESD-ISO", report: cleanReport))
        XCTAssertFalse(runner.recordedCalls.contains(where: { $0.executable == "/usr/bin/osascript" }))
        let mountCall = try XCTUnwrap(runner.recordedCalls.first(where: { $0.arguments.contains("mount-rw") }))
        XCTAssertEqual(mountCall.executable, "/usr/bin/sudo")
        XCTAssertEqual(mountCall.arguments.first, "-n")
        XCTAssertTrue(mountCall.arguments.contains(paths.installedInspectBinaryPath))
        XCTAssertTrue(mountCall.arguments.contains(paths.installedNTFS3GBinaryPath))

        // 5. Fallback to osascript if sudo -n unexpectedly reports password required
        runner.recordedCalls.removeAll()
        runner.handler = { exe, args in
            if exe == "/usr/bin/sudo" && args.last == "version" {
                return ProcessResult(exitCode: 0, stdout: "UNBOUNDFS_HELPER_OK\n")
            }
            if exe == "/usr/bin/sudo" {
                return ProcessResult(exitCode: 1, stderr: "sudo: a password is required")
            }
            if exe == "/usr/bin/osascript" {
                return ProcessResult(exitCode: 0, stdout: cleanJSON)
            }
            return ProcessResult(exitCode: 1, stderr: "unexpected")
        }
        let inspected = try coordinator.inspectPhysicalPartition(bsdName: "disk4s1")
        XCTAssertEqual(inspected, cleanReport)
        XCTAssertTrue(runner.recordedCalls.contains(where: { $0.executable == "/usr/bin/osascript" }))

        // 6. Install & Uninstall invoke unboundfs-passwordless-setup.sh via osascript with schema version
        runner.recordedCalls.removeAll()
        runner.handler = { _, _ in ProcessResult(exitCode: 0, stdout: "UNBOUNDFS_PASSWORDLESS=INSTALLED\n") }
        try coordinator.installPasswordlessHelper(forUsername: "ishara")
        let installCall = try XCTUnwrap(runner.recordedCalls.first)
        XCTAssertEqual(installCall.executable, "/usr/bin/osascript")
        XCTAssertTrue(installCall.arguments.joined(separator: " ").contains("unboundfs-passwordless-setup.sh"))
        XCTAssertTrue(installCall.arguments.joined(separator: " ").contains(PhysicalMountCoordinator.helperSchemaVersion))

        runner.recordedCalls.removeAll()
        try coordinator.uninstallPasswordlessHelper()
        let uninstallCall = try XCTUnwrap(runner.recordedCalls.first)
        XCTAssertEqual(uninstallCall.executable, "/usr/bin/osascript")
        XCTAssertTrue(uninstallCall.arguments.joined(separator: " ").contains("uninstall"))
    }
}
