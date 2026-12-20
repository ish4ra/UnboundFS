// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation
import XCTest
@testable import NTFSVolumeInspector
import UnboundFSCore

final class NTFSVolumeInspectorTests: XCTestCase {
    private var tempDirectory: URL!
    private let inspector = NTFSVolumeInspector()

    override func setUpWithError() throws {
        try super.setUpWithError()
        let base = FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("unboundfs-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        tempDirectory = dir
    }

    override func tearDownWithError() throws {
        if let dir = tempDirectory {
            try? FileManager.default.removeItem(at: dir)
        }
        try super.tearDownWithError()
    }

    private func writeTempImage(_ data: Data, name: String) throws -> URL {
        let url = tempDirectory.appendingPathComponent(name)
        try data.write(to: url, options: .atomic)
        return url
    }

    /// Inspects the image and asserts byte-for-byte SHA-256 immutability before and after inspection.
    private func inspectVerifyingImmutability(_ url: URL) throws -> VolumeSafetyReport {
        let beforeData = try Data(contentsOf: url)
        let beforeHash = TestSHA256.hexDigest(of: beforeData)

        let report = inspector.inspect(imagePath: url.path)

        let afterData = try Data(contentsOf: url)
        let afterHash = TestSHA256.hexDigest(of: afterData)
        XCTAssertEqual(beforeHash, afterHash, "NTFSVolumeInspector must never modify any byte of the inspected image")
        return report
    }

    // MARK: - Clean NTFS Images

    func testCleanNTFS4KBClusterIsEligibleAndDefaultsToReadOnly() throws {
        let builder = SyntheticNTFSImageBuilder()
        let url = try writeTempImage(builder.build(), name: "clean-4k.img")

        let report = try inspectVerifyingImmutability(url)

        XCTAssertEqual(report.filesystem, .ntfs)
        XCTAssertEqual(report.verdict, .eligibleForReadWrite)
        XCTAssertTrue(report.reasons.isEmpty)
        XCTAssertEqual(report.defaultMountPolicy, .default)
        XCTAssertEqual(report.defaultMountPolicy.requestedMode, .readOnly)
        XCTAssertEqual(MountPolicy.default.resolvedMountMode(for: report), .readOnly)
        XCTAssertEqual(MountPolicy(requestedMode: .readWrite).resolvedMountMode(for: report), .readWrite)

        let meta = try XCTUnwrap(report.metadata)
        XCTAssertEqual(meta.oemID, "NTFS    ")
        XCTAssertEqual(meta.volumeLabel, "UNBOUNDFS_TEST")
        XCTAssertEqual(meta.volumeSerialHex, "1122334455667788")
        XCTAssertEqual(meta.bytesPerSector, 512)
        XCTAssertEqual(meta.clusterSize, 4096)
        XCTAssertEqual(meta.mftRecordSize, 1024)
        XCTAssertEqual(meta.ntfsVersion, "3.1")
        XCTAssertEqual(meta.volumeFlags, 0x0000)
        XCTAssertEqual(meta.journalState, .uninitialized)
        XCTAssertEqual(meta.hibernationState, .notPresent)
    }

    func testCleanNTFS64KBClusterIsEligible() throws {
        var builder = SyntheticNTFSImageBuilder()
        builder.sectorsPerCluster = 128 // 64 KiB clusters
        builder.totalClusters = 32
        builder.logFile = .cleanRSTR
        let url = try writeTempImage(builder.build(), name: "clean-64k.img")

        let report = try inspectVerifyingImmutability(url)

        XCTAssertEqual(report.verdict, .eligibleForReadWrite)
        XCTAssertTrue(report.reasons.isEmpty)
        XCTAssertEqual(report.metadata?.clusterSize, 65536)
        XCTAssertEqual(report.metadata?.journalState, .clean)
    }

    // MARK: - Dirty $Volume Flag

    func testDirtyVolumeFlagForcesReadOnly() throws {
        var builder = SyntheticNTFSImageBuilder()
        builder.volumeFlags = 0x0001 // VOLUME_IS_DIRTY
        let url = try writeTempImage(builder.build(), name: "dirty.img")

        let report = try inspectVerifyingImmutability(url)

        XCTAssertEqual(report.filesystem, .ntfs)
        XCTAssertEqual(report.verdict, .forcedReadOnly)
        XCTAssertTrue(report.reasons.contains { $0.code == .dirtyVolume })
        XCTAssertEqual(MountPolicy(requestedMode: .readWrite).resolvedMountMode(for: report), .readOnly)
    }

    // MARK: - BitLocker & Non-NTFS Detection

    func testBitLockerOEMIDRefusesMount() throws {
        var builder = SyntheticNTFSImageBuilder()
        builder.oemID = "-FVE-FS-"
        let url = try writeTempImage(builder.build(), name: "bitlocker.img")

        let report = try inspectVerifyingImmutability(url)

        XCTAssertEqual(report.filesystem, .bitLocker)
        XCTAssertEqual(report.verdict, .refused)
        XCTAssertTrue(report.reasons.contains { $0.code == .bitLockerEncrypted })
        XCTAssertNil(MountPolicy.default.resolvedMountMode(for: report))
        XCTAssertNil(MountPolicy(requestedMode: .readWrite).resolvedMountMode(for: report))
    }

    func testNonNTFSOEMIDRefusesMount() throws {
        var builder = SyntheticNTFSImageBuilder()
        builder.oemID = "EXFAT   "
        let url = try writeTempImage(builder.build(), name: "exfat.img")

        let report = try inspectVerifyingImmutability(url)

        XCTAssertEqual(report.filesystem, .unknown)
        XCTAssertEqual(report.verdict, .refused)
        XCTAssertTrue(report.reasons.contains { $0.code == .notNTFSVolume })
    }

    // MARK: - Windows Hibernation / Fast Startup (hiberfil.sys)

    func testActiveResidentHiberfilLowercaseForcesReadOnly() throws {
        var builder = SyntheticNTFSImageBuilder()
        builder.hiberfil = .resident(Array("hibr\0\0\0\0".utf8))
        let url = try writeTempImage(builder.build(), name: "hiber-res.img")

        let report = try inspectVerifyingImmutability(url)

        XCTAssertEqual(report.verdict, .forcedReadOnly)
        XCTAssertEqual(report.metadata?.hibernationState, .active)
        XCTAssertTrue(report.reasons.contains { $0.code == .windowsHibernated })
    }

    func testActiveNonResidentHiberfilUppercaseForcesReadOnly() throws {
        var builder = SyntheticNTFSImageBuilder()
        builder.hiberfil = .nonResident(Array("HIBR".utf8) + [UInt8](repeating: 0, count: 4092))
        let url = try writeTempImage(builder.build(), name: "hiber-nonres.img")

        let report = try inspectVerifyingImmutability(url)

        XCTAssertEqual(report.verdict, .forcedReadOnly)
        XCTAssertEqual(report.metadata?.hibernationState, .active)
        XCTAssertTrue(report.reasons.contains { $0.code == .windowsHibernated })
    }

    func testZeroedInactiveHiberfilRemainsEligible() throws {
        var builder = SyntheticNTFSImageBuilder()
        builder.hiberfil = .nonResident([UInt8](repeating: 0, count: 4096))
        let url = try writeTempImage(builder.build(), name: "hiber-inactive.img")

        let report = try inspectVerifyingImmutability(url)

        XCTAssertEqual(report.verdict, .eligibleForReadWrite)
        XCTAssertEqual(report.metadata?.hibernationState, .inactive)
        XCTAssertTrue(report.reasons.isEmpty)
    }

    // MARK: - $LogFile Journal Checks

    func testUncleanLogFileForcesReadOnly() throws {
        var builder = SyntheticNTFSImageBuilder()
        builder.logFile = .uncleanRSTR
        let url = try writeTempImage(builder.build(), name: "unclean-log.img")

        let report = try inspectVerifyingImmutability(url)

        XCTAssertEqual(report.verdict, .forcedReadOnly)
        XCTAssertEqual(report.metadata?.journalState, .unclean)
        XCTAssertTrue(report.reasons.contains { $0.code == .uncleanJournal })
    }

    func testCleanSecondRestartPageWithHigherLSNIsEligible() throws {
        var builder = SyntheticNTFSImageBuilder()
        // Page 0 holds older mounted LSN (unclean); Page 1 holds newer cleanly unmounted LSN.
        builder.logFile = .dualRSTR(page0Clean: false, page0LSN: 500, page1Clean: true, page1LSN: 900)
        let url = try writeTempImage(builder.build(), name: "dual-log-clean-p1.img")

        let report = try inspectVerifyingImmutability(url)

        XCTAssertEqual(report.verdict, .eligibleForReadWrite)
        XCTAssertEqual(report.metadata?.journalState, .clean)
        XCTAssertTrue(report.reasons.isEmpty)
    }

    func testUncleanSecondRestartPageWithHigherLSNForcesReadOnly() throws {
        var builder = SyntheticNTFSImageBuilder()
        // Page 0 was clean earlier; Page 1 holds a newer unclean LSN.
        builder.logFile = .dualRSTR(page0Clean: true, page0LSN: 500, page1Clean: false, page1LSN: 900)
        let url = try writeTempImage(builder.build(), name: "dual-log-unclean-p1.img")

        let report = try inspectVerifyingImmutability(url)

        XCTAssertEqual(report.verdict, .forcedReadOnly)
        XCTAssertEqual(report.metadata?.journalState, .unclean)
        XCTAssertTrue(report.reasons.contains { $0.code == .uncleanJournal })
    }

    func testWindowsQuickRemovalV11UncleanLogFileReportsRecoverableJournalV1() throws {
        var builder = SyntheticNTFSImageBuilder()
        builder.logFile = .versionedRSTR(major: 1, minor: 1, isClean: false)
        let url = try writeTempImage(builder.build(), name: "quick-removal-v11.img")

        let report = try inspectVerifyingImmutability(url)

        XCTAssertEqual(report.verdict, .forcedReadOnly)
        XCTAssertEqual(report.metadata?.journalState, .unclean)
        XCTAssertTrue(report.isRecoverableV1JournalOnly)
        XCTAssertEqual(report.reasons.map(\.code), [.recoverableJournalV1])
    }

    func testWindowsQuickRemovalV11CombinedWithDirtyFlagIsNotRecoverableOnly() throws {
        var builder = SyntheticNTFSImageBuilder()
        builder.volumeFlags = 0x0001
        builder.logFile = .versionedRSTR(major: 1, minor: 1, isClean: false)
        let url = try writeTempImage(builder.build(), name: "quick-removal-v11-dirty.img")

        let report = try inspectVerifyingImmutability(url)

        XCTAssertEqual(report.verdict, .forcedReadOnly)
        XCTAssertFalse(report.isRecoverableV1JournalOnly)
        XCTAssertTrue(report.reasons.contains { $0.code == .dirtyVolume })
    }

    func testWindowsCachedV20LogFileHardBlocksAsUncleanJournal() throws {
        var builder = SyntheticNTFSImageBuilder()
        builder.logFile = .versionedRSTR(major: 2, minor: 0, isClean: true)
        let url = try writeTempImage(builder.build(), name: "cached-v20.img")

        let report = try inspectVerifyingImmutability(url)

        XCTAssertEqual(report.verdict, .forcedReadOnly)
        XCTAssertEqual(report.metadata?.journalState, .unclean)
        XCTAssertFalse(report.isRecoverableV1JournalOnly)
        XCTAssertTrue(report.reasons.contains { $0.code == .uncleanJournal })
    }

    // MARK: - Truncated, Corrupt, and Out-of-Bounds Robustness

    func testTruncatedBootSectorRefusesSafely() throws {
        let url = try writeTempImage(Data([0xEB, 0x52, 0x90, 0x4E, 0x54, 0x46, 0x53]), name: "truncated.img")

        let report = try inspectVerifyingImmutability(url)

        XCTAssertEqual(report.verdict, .refused)
        XCTAssertTrue(report.reasons.contains { $0.code == .truncatedImage })
    }

    func testMissingBootSignatureRefusesSafely() throws {
        var builder = SyntheticNTFSImageBuilder()
        builder.omitBootSignature = true
        let url = try writeTempImage(builder.build(), name: "bad-sig.img")

        let report = try inspectVerifyingImmutability(url)

        XCTAssertEqual(report.verdict, .refused)
        XCTAssertTrue(report.reasons.contains { $0.code == .invalidBootSector })
    }

    func testOutOfBoundsMFTClusterRefusesSafely() throws {
        var builder = SyntheticNTFSImageBuilder()
        builder.mftCluster = 999_999 // Far beyond 64-cluster image
        let url = try writeTempImage(builder.build(), name: "oob-mft.img")

        let report = try inspectVerifyingImmutability(url)

        XCTAssertEqual(report.verdict, .refused)
        XCTAssertTrue(report.reasons.contains { $0.code == .outOfBoundsMetadata })
    }

    func testCorruptedVolumeRecordFixupForcesReadOnly() throws {
        var builder = SyntheticNTFSImageBuilder()
        builder.corruptMFTRecord3Fixup = true
        let url = try writeTempImage(builder.build(), name: "corrupt-fixup.img")

        let report = try inspectVerifyingImmutability(url)

        XCTAssertEqual(report.verdict, .forcedReadOnly)
        XCTAssertTrue(report.reasons.contains { $0.code == .corruptedMetadata })
    }

    func testMissingFileRefusesGracefully() {
        let missingPath = tempDirectory.appendingPathComponent("does-not-exist.img").path
        let report = inspector.inspect(imagePath: missingPath)

        XCTAssertEqual(report.verdict, .refused)
        XCTAssertTrue(report.reasons.contains { $0.code == .imageUnreadable })
    }

    // MARK: - Sector-Aligned Raw Device Read Emulation (512 B & 4096 B)

    func testSectorAlignedReads512And4096MatchUnalignedBytes() throws {
        var builder = SyntheticNTFSImageBuilder()
        builder.hiberfil = .nonResident(Array("HIBR".utf8) + [UInt8](repeating: 0, count: 4092))
        let imageData = builder.build()
        let url = try writeTempImage(imageData, name: "aligned-test.img")

        let baseline = try ReadOnlyImageReader(path: url.path)
        let reader512 = try ReadOnlyImageReader(path: url.path, forcedAlignmentBlockSize: 512)
        let reader4096 = try ReadOnlyImageReader(path: url.path, forcedAlignmentBlockSize: 4096)

        XCTAssertEqual(reader512.alignmentBlockSize, 512)
        XCTAssertEqual(reader4096.alignmentBlockSize, 4096)

        // Test unaligned offsets, tiny 4-byte reads, and reads straddling 512B & 4096B boundaries.
        let ranges: [(UInt64, Int)] = [
            (0, 512),
            (3, 8),          // OEM ID inside sector 0
            (510, 4),        // straddles 512B sector boundary
            (4094, 6),       // straddles 4096B sector boundary
            (4096, 1024),    // single MFT record inside 4096B sector
            (16_384, 4),     // 4-byte hiberfil signature style read
            (UInt64(imageData.count - 5), 5) // exact tail of image
        ]

        for (offset, length) in ranges {
            let expected = try baseline.readBytes(at: offset, length: length)
            let got512 = try reader512.readBytes(at: offset, length: length)
            let got4096 = try reader4096.readBytes(at: offset, length: length)
            XCTAssertEqual(got512, expected, "512B aligned read mismatch at offset \(offset) len \(length)")
            XCTAssertEqual(got4096, expected, "4096B aligned read mismatch at offset \(offset) len \(length)")
        }

        // Verify full NTFS MFT + $Volume + $LogFile + non-resident hiberfil parsing under 4096B alignment.
        let bootBytes = try reader4096.readBytes(at: 0, length: 512)
        guard case .valid(let bootSector) = NTFSBootSector.parse(bootSector: bootBytes, imageSizeBytes: reader4096.fileSize) else {
            return XCTFail("Expected valid NTFS boot sector via 4096B aligned reader")
        }
        let parser = NTFSMFTParser(reader: reader4096, bootSector: bootSector)
        XCTAssertNotNil(parser.readMFTRecord(number: 0))
        XCTAssertFalse(parser.inspectVolumeRecord().isCorrupted)
        XCTAssertEqual(parser.inspectHibernationState(), .active)
    }

    // MARK: - $ATTRIBUTE_LIST (0x20) Extension MFT Record Support

    func testActiveHiberfilFoundThroughRootAttributeListExtensionRecord() throws {
        var builder = SyntheticNTFSImageBuilder()
        builder.logFile = .cleanRSTR
        builder.hiberfil = .nonResident(Array("HIBR".utf8) + [UInt8](repeating: 0, count: 4092))
        builder.putRootIndexAllocationInExtensionRecord = true
        let url = try writeTempImage(builder.build(), name: "attrlist-root-hiber.img")

        let report = try inspectVerifyingImmutability(url)

        XCTAssertEqual(report.verdict, .forcedReadOnly)
        XCTAssertEqual(report.metadata?.hibernationState, .active)
        XCTAssertTrue(report.reasons.contains { $0.code == .windowsHibernated })
    }

    func testLogFileInspectedThroughAttributeListExtensionRecord() throws {
        var cleanBuilder = SyntheticNTFSImageBuilder()
        cleanBuilder.logFile = .cleanRSTR
        cleanBuilder.putLogFileInExtensionRecord = true
        let cleanURL = try writeTempImage(cleanBuilder.build(), name: "attrlist-logfile-clean.img")

        let cleanReport = try inspectVerifyingImmutability(cleanURL)
        XCTAssertEqual(cleanReport.verdict, .eligibleForReadWrite)
        XCTAssertEqual(cleanReport.metadata?.journalState, .clean)

        var dirtyLogBuilder = SyntheticNTFSImageBuilder()
        dirtyLogBuilder.logFile = .versionedRSTR(major: 2, minor: 0, isClean: false)
        dirtyLogBuilder.putLogFileInExtensionRecord = true
        let dirtyURL = try writeTempImage(dirtyLogBuilder.build(), name: "attrlist-logfile-v2.img")

        let dirtyReport = try inspectVerifyingImmutability(dirtyURL)
        XCTAssertEqual(dirtyReport.verdict, .forcedReadOnly)
        XCTAssertEqual(dirtyReport.metadata?.journalState, .unclean)
        XCTAssertTrue(dirtyReport.reasons.contains { $0.code == .uncleanJournal })
    }

    func testCyclicAttributeListTerminatesSafelyWithoutHanging() throws {
        var builder = SyntheticNTFSImageBuilder()
        builder.logFile = .cleanRSTR
        builder.cyclicRootAttributeList = true
        let url = try writeTempImage(builder.build(), name: "attrlist-cyclic.img")

        let report = try inspectVerifyingImmutability(url)

        XCTAssertEqual(report.verdict, .eligibleForReadWrite)
        XCTAssertEqual(report.metadata?.hibernationState, .notPresent)
    }

    // MARK: - SHA-256 Known Vector Sanity Check

    func testSHA256HelperMatchesStandardVector() {
        XCTAssertEqual(
            TestSHA256.hexDigest(of: Data("abc".utf8)),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        )
    }
}
