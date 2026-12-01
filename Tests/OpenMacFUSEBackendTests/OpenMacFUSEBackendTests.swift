// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation
import XCTest
@testable import OpenMacFUSEBackend
import UnboundFSCore

private final class MockProcessRunner: ProcessRunning, @unchecked Sendable {
    struct Invocation: Equatable {
        let executablePath: String
        let arguments: [String]
        let environment: [String: String]
    }

    var invocations: [Invocation] = []
    var nextResult = ProcessResult(exitCode: 0)

    func run(
        executablePath: String,
        arguments: [String],
        environment: [String: String]
    ) throws -> ProcessResult {
        invocations.append(Invocation(
            executablePath: executablePath,
            arguments: arguments,
            environment: environment
        ))
        return nextResult
    }
}

final class OpenMacFUSEBackendTests: XCTestCase {
    private func sampleReport(
        verdict: SafetyVerdict,
        filesystem: FilesystemKind = .ntfs,
        label: String? = "DATA,WIN/1",
        reasons: [SafetyReason] = []
    ) -> VolumeSafetyReport {
        VolumeSafetyReport(
            targetPath: "/tmp/test.img",
            imageSizeBytes: 16_777_216,
            filesystem: filesystem,
            verdict: verdict,
            defaultMountPolicy: .default,
            reasons: reasons,
            metadata: filesystem == .ntfs ? VolumeMetadata(
                oemID: "NTFS    ",
                volumeLabel: label,
                volumeSerialHex: "1122334455667788",
                bytesPerSector: 512,
                clusterSize: 4096,
                mftRecordSize: 1024,
                indexBlockSize: 4096,
                totalSectors: 32767,
                mftClusterNumber: 4,
                ntfsVersion: "3.1",
                volumeFlags: 0,
                hibernationState: .notPresent,
                journalState: .clean
            ) : nil
        )
    }

    func testCleanImageDefaultsToReadOnlyMountArguments() throws {
        let runner = MockProcessRunner()
        let config = OpenMacFUSEConfiguration(ntfs3gBinaryPath: "/opt/unboundfs/ntfs-3g")
        let backend = OpenMacFUSEBackend(configuration: config, processRunner: runner, verifyExecutables: false)

        let report = sampleReport(verdict: .eligibleForReadWrite, label: "UBFS_4K")
        try backend.mount(
            deviceOrImagePath: "/tmp/clean-4k.img",
            mountPoint: "/tmp/mnt-ubfs",
            policy: .default,
            report: report
        )

        XCTAssertEqual(runner.invocations.count, 1)
        let call = try XCTUnwrap(runner.invocations.first)
        XCTAssertEqual(call.executablePath, "/opt/unboundfs/ntfs-3g")
        XCTAssertEqual(call.arguments, [
            "-o",
            "ro,noatime,openmacfuse_nfc=1,openmacfuse_case=insensitive,volname=UBFS_4K",
            "/tmp/clean-4k.img",
            "/tmp/mnt-ubfs"
        ])
    }

    func testVolumeLabelSanitizesCommasAndSlashes() throws {
        let config = OpenMacFUSEConfiguration(ntfs3gBinaryPath: "/opt/unboundfs/ntfs-3g")
        let backend = OpenMacFUSEBackend(configuration: config, verifyExecutables: false)
        let report = sampleReport(verdict: .eligibleForReadWrite, label: "My,Drive/Test")

        let (_, args) = try backend.buildMountArguments(
            deviceOrImagePath: "/tmp/test.img",
            mountPoint: "/tmp/mnt",
            policy: .default,
            report: report
        )

        XCTAssertTrue(args[1].contains("volname=MyDriveTest"))
        XCTAssertFalse(args[1].contains("My,Drive"))
    }

    func testRefusedBitLockerNeverInvokesBinary() {
        let runner = MockProcessRunner()
        let config = OpenMacFUSEConfiguration(ntfs3gBinaryPath: "/opt/unboundfs/ntfs-3g")
        let backend = OpenMacFUSEBackend(configuration: config, processRunner: runner, verifyExecutables: false)

        let reason = SafetyReason(
            code: .bitLockerEncrypted,
            summary: "BitLocker detected",
            remediation: "Decrypt on Windows"
        )
        let report = sampleReport(verdict: .refused, filesystem: .bitLocker, reasons: [reason])

        XCTAssertThrowsError(try backend.mount(
            deviceOrImagePath: "/tmp/bitlocker.img",
            mountPoint: "/tmp/mnt",
            policy: .default,
            report: report
        )) { error in
            XCTAssertEqual(error as? OpenMacFUSEBackendError, .mountRefused(reasons: [reason]))
        }
        XCTAssertTrue(runner.invocations.isEmpty)
    }

    func testForcedReadOnlyOverridesRequestedReadWriteEvenWhenExperimentalWritesEnabled() throws {
        let runner = MockProcessRunner()
        let config = OpenMacFUSEConfiguration(
            ntfs3gBinaryPath: "/opt/unboundfs/ntfs-3g",
            allowExperimentalWrites: true
        )
        let backend = OpenMacFUSEBackend(configuration: config, processRunner: runner, verifyExecutables: false)

        let dirtyReason = SafetyReason(
            code: .dirtyVolume,
            summary: "Volume is dirty",
            remediation: "Run chkdsk on Windows"
        )
        let report = sampleReport(verdict: .forcedReadOnly, label: "DIRTY", reasons: [dirtyReason])

        try backend.mount(
            deviceOrImagePath: "/tmp/dirty.img",
            mountPoint: "/tmp/mnt",
            policy: MountPolicy(requestedMode: .readWrite),
            report: report
        )

        XCTAssertEqual(runner.invocations.count, 1)
        let options = try XCTUnwrap(runner.invocations.first?.arguments[1])
        XCTAssertTrue(options.hasPrefix("ro,"))
        XCTAssertFalse(options.contains("rw"))
    }

    func testPhase2bReadOnlyGuardrailBlocksReadWriteByDefault() {
        let runner = MockProcessRunner()
        let config = OpenMacFUSEConfiguration(ntfs3gBinaryPath: "/opt/unboundfs/ntfs-3g")
        let backend = OpenMacFUSEBackend(configuration: config, processRunner: runner, verifyExecutables: false)
        let report = sampleReport(verdict: .eligibleForReadWrite)

        XCTAssertThrowsError(try backend.mount(
            deviceOrImagePath: "/tmp/clean.img",
            mountPoint: "/tmp/mnt",
            policy: MountPolicy(requestedMode: .readWrite),
            report: report
        )) { error in
            XCTAssertEqual(error as? OpenMacFUSEBackendError, .experimentalWriteBlocked)
        }
        XCTAssertTrue(runner.invocations.isEmpty)
    }

    func testPhysicalBlockDevicesBlockedByDefault() {
        let runner = MockProcessRunner()
        let config = OpenMacFUSEConfiguration(ntfs3gBinaryPath: "/opt/unboundfs/ntfs-3g")
        let backend = OpenMacFUSEBackend(configuration: config, processRunner: runner, verifyExecutables: false)
        let report = sampleReport(verdict: .eligibleForReadWrite)

        for device in ["/dev/disk4s1", "/dev/rdisk4s1"] {
            XCTAssertThrowsError(try backend.mount(
                deviceOrImagePath: device,
                mountPoint: "/tmp/mnt",
                policy: .default,
                report: report
            )) { error in
                XCTAssertEqual(error as? OpenMacFUSEBackendError, .physicalDeviceBlocked(path: device))
            }
        }
        XCTAssertTrue(runner.invocations.isEmpty)
    }

    func testUnmountInvokesConfiguredUmountBinary() throws {
        let runner = MockProcessRunner()
        let config = OpenMacFUSEConfiguration(
            ntfs3gBinaryPath: "/opt/unboundfs/ntfs-3g",
            umountBinaryPath: "/sbin/umount"
        )
        let backend = OpenMacFUSEBackend(configuration: config, processRunner: runner, verifyExecutables: false)

        try backend.unmount(mountPoint: "/tmp/mnt-ubfs")

        XCTAssertEqual(runner.invocations.count, 1)
        XCTAssertEqual(runner.invocations.first?.executablePath, "/sbin/umount")
        XCTAssertEqual(runner.invocations.first?.arguments, ["/tmp/mnt-ubfs"])
    }
}
