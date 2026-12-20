// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation
import XCTest
import UnboundFSCore
import UnboundFSDriveMonitor

final class DriveMonitorTests: XCTestCase {
    func testParserDetectsExternalNTFSPartition() {
        let desc = DiskArbitrationDescription(
            bsdName: "disk4s1",
            volumeName: "WINDOWS_SSD",
            volumeKind: "ntfs",
            mountPath: "/Volumes/WINDOWS_SSD",
            mediaSize: 500_000_000_000,
            availableBytes: 120_000_000_000,
            isInternal: false,
            isRemovable: true,
            isWritable: true,
            isWholeDisk: false
        )

        let drive = DiskArbitrationDescriptionParser.parseExternalNTFSDrive(from: desc)
        XCTAssertNotNil(drive)
        XCTAssertEqual(drive?.id, "disk4s1")
        XCTAssertEqual(drive?.wholeDiskBSDName, "disk4")
        XCTAssertEqual(drive?.volumeName, "WINDOWS_SSD")
        XCTAssertEqual(drive?.mountPoint, "/Volumes/WINDOWS_SSD")
        XCTAssertEqual(drive?.rawDevicePath, "/dev/rdisk4s1")
        XCTAssertTrue(drive?.isNTFS == true)
        XCTAssertTrue(drive?.isMounted == true)
    }

    func testParserExcludesInternalDisksWholeDisksAndNonNTFS() {
        let internalNTFS = DiskArbitrationDescription(
            bsdName: "disk0s4",
            volumeName: "BOOTCAMP",
            volumeKind: "ntfs",
            mountPath: "/Volumes/BOOTCAMP",
            mediaSize: 100_000_000_000,
            isInternal: true,
            isRemovable: false,
            isWritable: true,
            isWholeDisk: false
        )
        XCTAssertNil(DiskArbitrationDescriptionParser.parseExternalNTFSDrive(from: internalNTFS))

        let wholeDisk = DiskArbitrationDescription(
            bsdName: "disk4",
            volumeName: nil,
            volumeKind: "ntfs",
            mountPath: nil,
            mediaSize: 500_000_000_000,
            isInternal: false,
            isRemovable: true,
            isWritable: true,
            isWholeDisk: true
        )
        XCTAssertNil(DiskArbitrationDescriptionParser.parseExternalNTFSDrive(from: wholeDisk))

        let externalAPFS = DiskArbitrationDescription(
            bsdName: "disk5s1",
            volumeName: "Backup",
            volumeKind: "apfs",
            mountPath: "/Volumes/Backup",
            mediaSize: 500_000_000_000,
            isInternal: false,
            isRemovable: true,
            isWritable: true,
            isWholeDisk: false
        )
        XCTAssertNil(DiskArbitrationDescriptionParser.parseExternalNTFSDrive(from: externalAPFS))
    }

    func testParserUsesFallbackNameWhenVolumeLabelEmpty() {
        let desc = DiskArbitrationDescription(
            bsdName: "disk6s2",
            volumeName: "   ",
            volumeKind: "NTFS",
            mountPath: nil,
            mediaSize: 64_000_000_000,
            isInternal: false,
            isRemovable: true,
            isWritable: true,
            isWholeDisk: false
        )

        let drive = DiskArbitrationDescriptionParser.parseExternalNTFSDrive(from: desc)
        XCTAssertEqual(drive?.volumeName, "NTFS Volume (disk6s2)")
        XCTAssertEqual(drive?.wholeDiskBSDName, "disk6")
        XCTAssertFalse(drive?.isMounted == true)
    }

    func testDiagnosticsPresenterExplainsAllSafetyVerdicts() {
        let cleanReport = VolumeSafetyReport(
            targetPath: "/tmp/clean.img",
            imageSizeBytes: 16_777_216,
            filesystem: .ntfs,
            verdict: .eligibleForReadWrite,
            reasons: [],
            metadata: nil
        )
        let cleanSummary = DriveDiagnosticsPresenter.summarize(report: cleanReport)
        XCTAssertEqual(cleanSummary.badge, .readyReadOnly)
        XCTAssertTrue(cleanSummary.headline.contains("safety checks"))

        let hiberReport = VolumeSafetyReport(
            targetPath: "/tmp/hiber.img",
            imageSizeBytes: 16_777_216,
            filesystem: .ntfs,
            verdict: .forcedReadOnly,
            reasons: [SafetyReason(code: .windowsHibernated, summary: "Active hiberfil.sys", remediation: "Shut down Windows")],
            metadata: nil
        )
        let hiberSummary = DriveDiagnosticsPresenter.summarize(report: hiberReport)
        XCTAssertEqual(hiberSummary.badge, .protectedReadOnly)
        XCTAssertTrue(hiberSummary.headline.contains("Fast Startup"))

        let dirtyReport = VolumeSafetyReport(
            targetPath: "/tmp/dirty.img",
            imageSizeBytes: 16_777_216,
            filesystem: .ntfs,
            verdict: .forcedReadOnly,
            reasons: [SafetyReason(code: .dirtyVolume, summary: "Dirty", remediation: "Run chkdsk")],
            metadata: nil
        )
        let dirtySummary = DriveDiagnosticsPresenter.summarize(report: dirtyReport)
        XCTAssertEqual(dirtySummary.badge, .protectedReadOnly)
        XCTAssertTrue(dirtySummary.detail.contains("chkdsk"))

        let bitLockerReport = VolumeSafetyReport(
            targetPath: "/tmp/bitlocker.img",
            imageSizeBytes: 16_777_216,
            filesystem: .bitLocker,
            verdict: .refused,
            reasons: [SafetyReason(code: .bitLockerEncrypted, summary: "BitLocker", remediation: "Unlock on Windows")],
            metadata: nil
        )
        let blSummary = DriveDiagnosticsPresenter.summarize(report: bitLockerReport)
        XCTAssertEqual(blSummary.badge, .refusedEncrypted)
        XCTAssertTrue(blSummary.badgeTitle.contains("BitLocker"))

        let fdaReport = VolumeSafetyReport(
            targetPath: "/dev/rdisk4s1",
            imageSizeBytes: 0,
            filesystem: .unknown,
            verdict: .refused,
            reasons: [SafetyReason(code: .fullDiskAccessRequired, summary: "EPERM", remediation: "Enable Full Disk Access")],
            metadata: nil
        )
        let fdaSummary = DriveDiagnosticsPresenter.summarize(report: fdaReport)
        XCTAssertEqual(fdaSummary.badge, .needsElevationToInspect)
        XCTAssertTrue(fdaSummary.headline.contains("Full Disk Access"))

        let busyReport = VolumeSafetyReport(
            targetPath: "/dev/rdisk4s1",
            imageSizeBytes: 0,
            filesystem: .unknown,
            verdict: .refused,
            reasons: [SafetyReason(code: .deviceBusy, summary: "EBUSY", remediation: "Close Finder")],
            metadata: nil
        )
        let busySummary = DriveDiagnosticsPresenter.summarize(report: busyReport)
        XCTAssertEqual(busySummary.badge, .protectedReadOnly)
        XCTAssertTrue(busySummary.badgeTitle.contains("Busy"))
    }

    func testByteFormatterOutputsReadableSizes() {
        XCTAssertEqual(DriveDiagnosticsPresenter.formatByteCount(512), "512 B")
        XCTAssertEqual(DriveDiagnosticsPresenter.formatByteCount(16_000_000), "16.0 MB")
        XCTAssertEqual(DriveDiagnosticsPresenter.formatByteCount(500_000_000_000), "500.0 GB")
    }

    func testNewDrivePromptTrackerLifecycle() {
        var tracker = NewDrivePromptTracker()
        let existingDrive = DetectedDrive(
            id: "disk4s1",
            wholeDiskBSDName: "disk4",
            volumeName: "Existing",
            filesystemKindName: "ntfs",
            mountPoint: "/Volumes/Existing"
        )
        let newUSB = DetectedDrive(
            id: "disk17s1",
            wholeDiskBSDName: "disk17",
            volumeName: "ESD-ISO",
            filesystemKindName: "ntfs",
            mountPoint: "/Volumes/ESD-ISO"
        )

        // 1. Already-attached drives on initial launch must NOT trigger popup.
        XCTAssertNil(tracker.process(drives: [existingDrive], activeManagedBSDs: []))

        // 2. Newly plugged-in drive triggers popup once.
        XCTAssertEqual(tracker.process(drives: [existingDrive, newUSB], activeManagedBSDs: []), newUSB)

        // 3. Subsequent refresh/callback for the same drive does NOT re-prompt.
        XCTAssertNil(tracker.process(drives: [existingDrive, newUSB], activeManagedBSDs: []))

        // 4. Switching to R/W and back to Read-Only does NOT re-prompt.
        XCTAssertNil(tracker.process(drives: [existingDrive], activeManagedBSDs: ["disk17s1"]))
        XCTAssertNil(tracker.process(drives: [existingDrive, newUSB], activeManagedBSDs: []))

        // 5. Physically unplugging clears the prompt memory, so re-plugging prompts again.
        XCTAssertNil(tracker.process(drives: [existingDrive], activeManagedBSDs: []))
        XCTAssertEqual(tracker.process(drives: [existingDrive, newUSB], activeManagedBSDs: []), newUSB)
    }

    func testAutoMountDriveStoreMatchesAcrossBSDChangesAndPersistsJSON() throws {
        var store = AutoMountDriveStore()
        let firstPlug = DetectedDrive(
            id: "disk4s1",
            wholeDiskBSDName: "disk4",
            volumeName: "ESD-ISO",
            filesystemKindName: "ntfs",
            mountPoint: "/Volumes/ESD-ISO",
            totalBytes: 15_500_000_000,
            volumeUUID: "E4B20A11-1111-2222-3333-444455556666"
        )
        let secondPlugNewBSD = DetectedDrive(
            id: "disk17s1",
            wholeDiskBSDName: "disk17",
            volumeName: "ESD-ISO",
            filesystemKindName: "ntfs",
            mountPoint: "/Volumes/ESD-ISO",
            totalBytes: 15_500_000_000,
            volumeUUID: "e4b20a11-1111-2222-3333-444455556666"
        )
        let differentDrive = DetectedDrive(
            id: "disk18s1",
            wholeDiskBSDName: "disk18",
            volumeName: "BACKUP",
            filesystemKindName: "ntfs",
            mountPoint: "/Volumes/BACKUP",
            totalBytes: 500_000_000_000,
            volumeUUID: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"
        )

        XCTAssertFalse(store.isRemembered(firstPlug))
        store.remember(drive: firstPlug, allowRecoverableV1Journal: true)
        XCTAssertEqual(store.count, 1)

        // Matches the exact same physical USB drive even when macOS assigns a different BSD name
        let matched = try XCTUnwrap(store.rule(for: secondPlugNewBSD))
        XCTAssertTrue(matched.allowRecoverableV1Journal)
        XCTAssertFalse(store.isRemembered(differentDrive))

        // Matches even if a transient DiskArbitration callback omits volumeUUID and mediaSize differs slightly
        let transientWithoutUUID = DetectedDrive(
            id: "disk19s1",
            wholeDiskBSDName: "disk19",
            volumeName: "ESD-ISO",
            filesystemKindName: "ntfs",
            mountPoint: "/Volumes/ESD-ISO",
            totalBytes: 15_450_000_000,
            volumeUUID: nil
        )
        XCTAssertTrue(store.isRemembered(transientWithoutUUID))

        // Round-trip JSON persistence
        let encoded = try XCTUnwrap(store.encodeJSONData())
        var decoded = AutoMountDriveStore.decode(from: encoded)
        XCTAssertEqual(decoded.count, 1)
        XCTAssertTrue(decoded.isRemembered(secondPlugNewBSD))

        decoded.forget(drive: secondPlugNewBSD)
        XCTAssertEqual(decoded.count, 0)
        XCTAssertFalse(decoded.isRemembered(firstPlug))
    }

    func testNewDrivePromptTrackerReturnsAllSimultaneousHubDrives() {
        var tracker = NewDrivePromptTracker()
        let initial = DetectedDrive(
            id: "disk4s1",
            wholeDiskBSDName: "disk4",
            volumeName: "Existing",
            filesystemKindName: "ntfs",
            mountPoint: "/Volumes/Existing"
        )
        let hubA = DetectedDrive(
            id: "disk6s1",
            wholeDiskBSDName: "disk6",
            volumeName: "SSD_PartA",
            filesystemKindName: "ntfs",
            mountPoint: "/Volumes/SSD_PartA"
        )
        let hubB = DetectedDrive(
            id: "disk6s2",
            wholeDiskBSDName: "disk6",
            volumeName: "SSD_PartB",
            filesystemKindName: "ntfs",
            mountPoint: "/Volumes/SSD_PartB"
        )

        XCTAssertTrue(tracker.processNewDrives(drives: [initial], activeManagedBSDs: []).isEmpty)

        // Plugging in a multi-partition NTFS SSD (or USB hub with 2 drives) returns BOTH drives.
        let added = tracker.processNewDrives(drives: [initial, hubA, hubB], activeManagedBSDs: [])
        XCTAssertEqual(added, [hubA, hubB])

        // Re-running with same state returns empty.
        XCTAssertTrue(tracker.processNewDrives(drives: [initial, hubA, hubB], activeManagedBSDs: []).isEmpty)
    }

    func testMacOSMetadataCleanerVerifiesAppleDoubleMagicAndPreservesUserFilesAndSymlinks() throws {
        let fm = FileManager.default
        let rootDir = fm.temporaryDirectory.appendingPathComponent("unboundfs-cleaner-test-\(UUID().uuidString)", isDirectory: true)
        let outsideDir = fm.temporaryDirectory.appendingPathComponent("unboundfs-cleaner-outside-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: rootDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: outsideDir, withIntermediateDirectories: true)
        defer {
            try? fm.removeItem(at: rootDir)
            try? fm.removeItem(at: outsideDir)
        }

        // 1. Root junk directories (.Trashes, .fseventsd)
        let trashesDir = rootDir.appendingPathComponent(".Trashes", isDirectory: true)
        try fm.createDirectory(at: trashesDir, withIntermediateDirectories: true)
        try Data(repeating: 0x41, count: 120).write(to: trashesDir.appendingPathComponent("deleted.bin"))

        // 2. .DS_Store in root & subfolder
        let rootDS = rootDir.appendingPathComponent(".DS_Store")
        try Data(repeating: 0x42, count: 64).write(to: rootDS)

        let subDir = rootDir.appendingPathComponent("Documents", isDirectory: true)
        try fm.createDirectory(at: subDir, withIntermediateDirectories: true)
        let subDS = subDir.appendingPathComponent(".DS_Store")
        try Data(repeating: 0x43, count: 48).write(to: subDS)

        // 3. Valid AppleDouble sidecar (00 05 16 07)
        let validAppleDouble = subDir.appendingPathComponent("._photo.jpg")
        try Data([0x00, 0x05, 0x16, 0x07, 0x00, 0x02, 0x00, 0x00, 0xAA, 0xBB]).write(to: validAppleDouble)

        // 4. User file whose name starts with "._" but is NOT AppleDouble — MUST BE PRESERVED!
        let userDotUnderscore = subDir.appendingPathComponent("._custom_config.txt")
        try Data("user-data-keep-me".utf8).write(to: userDotUnderscore)

        // 5. Regular user file — MUST BE PRESERVED!
        let normalFile = subDir.appendingPathComponent("notes.txt")
        try Data("hello world".utf8).write(to: normalFile)

        // 6. Symlink pointing outside to a directory containing .DS_Store — MUST NOT BE TRAVERSED!
        let outsideDS = outsideDir.appendingPathComponent(".DS_Store")
        try Data(repeating: 0x55, count: 32).write(to: outsideDS)
        let symlinkURL = rootDir.appendingPathComponent("external_link")
        try fm.createSymbolicLink(at: symlinkURL, withDestinationURL: outsideDir)

        // Safety gate: production clean() refuses paths outside /Volumes/<name>.
        XCTAssertFalse(MacOSMetadataCleaner.isAllowedVolumeMountPoint(rootDir.path))
        XCTAssertTrue(MacOSMetadataCleaner.isAllowedVolumeMountPoint("/Volumes/ESD-ISO"))
        XCTAssertFalse(MacOSMetadataCleaner.isAllowedVolumeMountPoint("/Volumes/ESD-ISO/sub"))
        XCTAssertFalse(MacOSMetadataCleaner.isAllowedVolumeMountPoint("/Volumes/.."))

        let blockedResult = MacOSMetadataCleaner.clean(volumeMountPoint: rootDir.path)
        XCTAssertEqual(blockedResult.totalItemsRemoved, 0)
        XCTAssertTrue(fm.fileExists(atPath: rootDS.path))

        // Allowed test-directory clean removes verified junk only.
        let result = MacOSMetadataCleaner.clean(volumeMountPoint: rootDir.path, allowAnyDirectoryForTesting: true)
        XCTAssertEqual(result.filesRemoved, 3)       // root .DS_Store, sub .DS_Store, valid ._photo.jpg
        XCTAssertEqual(result.directoriesRemoved, 1) // .Trashes
        XCTAssertEqual(result.bytesReclaimed, 120 + 64 + 48 + 10)
        XCTAssertEqual(result.skippedCount, 0)

        XCTAssertFalse(fm.fileExists(atPath: trashesDir.path))
        XCTAssertFalse(fm.fileExists(atPath: rootDS.path))
        XCTAssertFalse(fm.fileExists(atPath: subDS.path))
        XCTAssertFalse(fm.fileExists(atPath: validAppleDouble.path))

        // Preserved invariants
        XCTAssertTrue(fm.fileExists(atPath: userDotUnderscore.path))
        XCTAssertTrue(fm.fileExists(atPath: normalFile.path))
        XCTAssertTrue(fm.fileExists(atPath: outsideDS.path))
    }

    func testDiagnosticsReportBuilderIncludesReadinessMetadata() {
        let report = DiagnosticsReportBuilder.buildReport(
            appVersion: "0.3.0-beta.1",
            osVersion: "macOS 15.6",
            architecture: "arm64",
            updateChannel: .beta,
            drives: [],
            activeReadWriteMounts: [:],
            entries: [DiagnosticsEntry(timestampISO8601: "2026-12-20T00:00:00Z", category: "app", message: "Booted")],
            openMacFUSELogTail: nil,
            fullDiskAccessGranted: true,
            passwordlessModeSummary: "installed_and_current",
            persistentSigningSummary: "active (abcdef123456…)",
            appearanceMode: "dark"
        )

        XCTAssertTrue(report.contains("Full Disk Access: `granted`"))
        XCTAssertTrue(report.contains("Passwordless Helper: `installed_and_current`"))
        XCTAssertTrue(report.contains("Persistent App Identity: `active (abcdef123456…)`"))
        XCTAssertTrue(report.contains("Theme: `dark`"))
    }
}
