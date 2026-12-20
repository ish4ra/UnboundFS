// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation
import OpenMacFUSEBackend
import XCTest

private struct MockBlockerProcessRunner: ProcessRunning {
    let result: ProcessResult

    func run(
        executablePath: String,
        arguments: [String],
        environment: [String: String]
    ) throws -> ProcessResult {
        result
    }
}

final class VolumeProcessInspectorTests: XCTestCase {
    func testParseLsofFieldOutputGroupsByPIDMapsFriendlyNamesAndUnescapesSpaces() {
        let sampleLsofOutput = """
        p412
        cGoogle\\x20Chrome
        n/Volumes/ESD-ISO/Downloads/report.pdf
        n/Volumes/ESD-ISO/Downloads/report.pdf
        n/Volumes/ESD-ISO/Downloads/archive.zip
        p109
        cmds_stores
        n/Volumes/ESD-ISO/.Spotlight-V100/Store-V2
        p888
        cQuickLookSatellite
        n/Volumes/ESD-ISO/Photos/vacation.jpg
        p555
        cntfs-3g
        n/Volumes/ESD-ISO
        p999
        cUnboundFS
        n/Volumes/ESD-ISO
        p701
        czsh
        n/Volumes/ESD-ISO
        n/Volumes/ESD-ISO/Projects/app
        n/Volumes/OtherDrive/ignored.txt
        """

        let blockers = VolumeProcessInspector.parseLsofFieldOutput(
            sampleLsofOutput,
            mountPoint: "/Volumes/ESD-ISO",
            excludingPID: 999
        )

        // ntfs-3g and excluded PID 999 must be filtered out; 4 real blockers remain.
        XCTAssertEqual(blockers.count, 4)

        // Sorted by openFileCount descending, then displayName ascending.
        XCTAssertEqual(blockers[0].pid, 412)
        XCTAssertEqual(blockers[0].processName, "Google Chrome")
        XCTAssertEqual(blockers[0].displayName, "Google Chrome")
        XCTAssertEqual(blockers[0].openFileCount, 2)
        XCTAssertEqual(blockers[0].samplePaths, ["Downloads/report.pdf", "Downloads/archive.zip"])

        XCTAssertEqual(blockers[1].pid, 701)
        XCTAssertEqual(blockers[1].displayName, "Terminal Shell (zsh)")
        XCTAssertEqual(blockers[1].openFileCount, 2)
        XCTAssertEqual(blockers[1].samplePaths, ["/ (root directory)", "Projects/app"])

        XCTAssertEqual(blockers[2].pid, 888)
        XCTAssertEqual(blockers[2].displayName, "Quick Look Preview")
        XCTAssertEqual(blockers[2].openFileCount, 1)
        XCTAssertEqual(blockers[2].samplePaths, ["Photos/vacation.jpg"])

        XCTAssertEqual(blockers[3].pid, 109)
        XCTAssertEqual(blockers[3].displayName, "Spotlight Indexing")
        XCTAssertEqual(blockers[3].openFileCount, 1)
    }

    func testInspectBlockingProcessesRejectsUnsafeMountPath() {
        let runner = MockBlockerProcessRunner(
            result: ProcessResult(exitCode: 0, stdout: "p10\ncFinder\nn/tmp/evil\n")
        )
        let blockers = VolumeProcessInspector.inspectBlockingProcesses(
            mountPoint: "/tmp/evil",
            currentPID: 1,
            processRunner: runner
        )
        XCTAssertTrue(blockers.isEmpty)
    }

    func testInspectBlockingProcessesHandlesEmptyExitOneGracefully() {
        let runner = MockBlockerProcessRunner(
            result: ProcessResult(exitCode: 1, stdout: "", stderr: "")
        )
        let blockers = VolumeProcessInspector.inspectBlockingProcesses(
            mountPoint: "/Volumes/ESD-ISO",
            currentPID: 1,
            processRunner: runner
        )
        XCTAssertTrue(blockers.isEmpty)
    }

    func testSanitizeVolumeDirectoryNameCollapsesRepeatedSpaces() {
        XCTAssertEqual(
            PhysicalMountCoordinator.sanitizeVolumeDirectoryName("Work & Media"),
            "Work Media"
        )
        XCTAssertEqual(
            PhysicalMountCoordinator.sanitizeVolumeDirectoryName("  Backup   2026 / NTFS  "),
            "Backup 2026 NTFS"
        )
    }
}
