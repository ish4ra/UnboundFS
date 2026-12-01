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

    // MARK: - SHA-256 Known Vector Sanity Check

    func testSHA256HelperMatchesStandardVector() {
        XCTAssertEqual(
            TestSHA256.hexDigest(of: Data("abc".utf8)),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        )
    }
}
