// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation
import XCTest
@testable import OpenMacFUSEBackend
import UnboundFSCore

private final class CoordinatorMockRunner: ProcessRunning, @unchecked Sendable {
    var lastExecutable: String?
    var lastArguments: [String] = []
    var nextResult = ProcessResult(exitCode: 0)

    func run(
        executablePath: String,
        arguments: [String],
        environment: [String: String]
    ) throws -> ProcessResult {
        lastExecutable = executablePath
        lastArguments = arguments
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
}
