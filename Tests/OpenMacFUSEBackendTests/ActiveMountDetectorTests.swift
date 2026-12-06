// SPDX-License-Identifier: GPL-2.0-or-later

import XCTest
@testable import OpenMacFUSEBackend

final class ActiveMountDetectorTests: XCTestCase {
    func testDetectsSingleAndSpacedVolumeNames() {
        let psOutput = """
        COMMAND
        /sbin/launchd
        /Applications/UnboundFS.app/Contents/Resources/bin/ntfs-3g -o rw,recover,windows_names,noatime,uid=501,gid=20,openmacfuse_nfc=1,openmacfuse_case=insensitive,volname=ESD-ISO /dev/disk17s1 /Volumes/ESD-ISO
        /Applications/UnboundFS.app/Contents/Resources/bin/ntfs-3g -o rw,windows_names,noatime,uid=501,gid=20,openmacfuse_nfc=1,openmacfuse_case=insensitive,volname=New Volume /dev/disk4s1 /Volumes/New Volume
        """

        let mountOutput = """
        /dev/disk3s1s1 on / (apfs, sealed, local, read-only, journaled)
        127.0.0.1:/ on /Volumes/ESD-ISO (nfs, nodev, nosuid, mounted by root)
        127.0.0.1:/ on /Volumes/New Volume (nfs, nodev, nosuid, mounted by root)
        """

        let mounts = ActiveOpenMacFUSEMountDetector.parseActiveMounts(
            psOutput: psOutput,
            mountOutput: mountOutput
        )

        XCTAssertEqual(mounts, [
            ActiveManagedMount(bsdName: "disk17s1", mountPoint: "/Volumes/ESD-ISO"),
            ActiveManagedMount(bsdName: "disk4s1", mountPoint: "/Volumes/New Volume")
        ])
    }

    func testIgnoresUnmountedProcessesDisk0AndNonOpenMacFUSE() {
        let psOutput = """
        /Applications/UnboundFS.app/Contents/Resources/bin/ntfs-3g -o rw,openmacfuse_nfc=1 /dev/disk0s4 /Volumes/BOOTCAMP
        /Applications/UnboundFS.app/Contents/Resources/bin/ntfs-3g -o rw,openmacfuse_nfc=1 /dev/disk8s1 /Volumes/STALE
        /usr/local/bin/ntfs-3g -o rw /dev/disk9s1 /Volumes/OTHER_TOOL
        """

        let mountOutput = """
        127.0.0.1:/ on /Volumes/BOOTCAMP (nfs, nodev, nosuid)
        127.0.0.1:/ on /Volumes/OTHER_TOOL (nfs, nodev, nosuid)
        """

        let mounts = ActiveOpenMacFUSEMountDetector.parseActiveMounts(
            psOutput: psOutput,
            mountOutput: mountOutput
        )

        XCTAssertTrue(mounts.isEmpty)
    }

    func testLiveVsStaleMountFilteringWhenDeviceDisappears() {
        final class StubRunner: ProcessRunning, @unchecked Sendable {
            func run(executablePath: String, arguments: [String], environment: [String: String]) throws -> ProcessResult {
                if executablePath == "/bin/ps" {
                    return ProcessResult(
                        exitCode: 0,
                        stdout: """
                        /Applications/UnboundFS.app/Contents/Resources/bin/ntfs-3g -o rw,openmacfuse_nfc=1 /dev/disk4s1 /Volumes/ESD-ISO
                        /Applications/UnboundFS.app/Contents/Resources/bin/ntfs-3g -o rw,openmacfuse_nfc=1 /dev/disk5s1 /Volumes/ESD-ISO-2
                        """
                    )
                }
                return ProcessResult(
                    exitCode: 0,
                    stdout: """
                    127.0.0.1:/ on /Volumes/ESD-ISO (nfs, nodev, nosuid)
                    127.0.0.1:/ on /Volumes/ESD-ISO-2 (nfs, nodev, nosuid)
                    """
                )
            }
        }

        let runner = StubRunner()
        // Simulate disk4s1 was physically unplugged while disk5s1 is live
        let live = ActiveOpenMacFUSEMountDetector.detectLiveMounts(
            processRunner: runner,
            deviceExists: { $0 == "disk5s1" }
        )
        let stale = ActiveOpenMacFUSEMountDetector.detectStaleMounts(
            processRunner: runner,
            deviceExists: { $0 == "disk5s1" }
        )

        XCTAssertEqual(live, [ActiveManagedMount(bsdName: "disk5s1", mountPoint: "/Volumes/ESD-ISO-2")])
        XCTAssertEqual(stale, [ActiveManagedMount(bsdName: "disk4s1", mountPoint: "/Volumes/ESD-ISO")])
    }

    func testSystemProcessRunnerHandlesLargeStdoutAndStderrWithoutDeadlock() throws {
        // Emit 256 KB to stdout and 256 KB to stderr simultaneously — far exceeding
        // macOS/Linux 64 KB POSIX pipe buffers. If stdout/stderr were not drained
        // concurrently before waitUntilExit(), this would deadlock permanently.
        let runner = SystemProcessRunner()
        let script = """
        awk 'BEGIN {
            s = "";
            for (i = 0; i < 64; i++) s = s "A";
            for (j = 0; j < 4096; j++) {
                print s;
                print s > "/dev/stderr";
            }
        }'
        """
        let result = try runner.run(
            executablePath: "/bin/sh",
            arguments: ["-c", script],
            environment: [:]
        )
        XCTAssertEqual(result.exitCode, 0)
        XCTAssertGreaterThan(result.stdout.utf8.count, 250_000)
        XCTAssertGreaterThan(result.stderr.utf8.count, 250_000)
    }
}
