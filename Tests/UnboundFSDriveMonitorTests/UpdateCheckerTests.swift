// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation
import XCTest
import UnboundFSCore
import UnboundFSDriveMonitor

final class UpdateCheckerTests: XCTestCase {
    func testSemanticVersionOrderingWithPrereleases() throws {
        let a1 = try XCTUnwrap(SemanticVersion(parsing: "v0.1.0-alpha.1"))
        let a2 = try XCTUnwrap(SemanticVersion(parsing: "0.1.0-alpha.2"))
        let a10 = try XCTUnwrap(SemanticVersion(parsing: "0.1.0-alpha.10"))
        let b1 = try XCTUnwrap(SemanticVersion(parsing: "v0.1.0-beta.1"))
        let rel = try XCTUnwrap(SemanticVersion(parsing: "v0.1.0"))
        let next = try XCTUnwrap(SemanticVersion(parsing: "0.2.0"))

        XCTAssertTrue(a1 < a2)
        XCTAssertTrue(a2 < a10)
        XCTAssertTrue(a10 < b1)
        XCTAssertTrue(b1 < rel)
        XCTAssertTrue(rel < next)
        XCTAssertTrue(a1.isPrerelease)
        XCTAssertFalse(rel.isPrerelease)
        XCTAssertEqual(UpdateChannel.defaultChannel(for: a1), .beta)
        XCTAssertEqual(UpdateChannel.defaultChannel(for: rel), .stable)
    }

    func testUpdateFeedSelectorRespectsStableAndBetaChannels() throws {
        let current = try XCTUnwrap(SemanticVersion(parsing: "0.1.0-alpha.1"))

        let betaRelease = GitHubReleaseRecord(
            tagName: "v0.1.0-alpha.2",
            name: "UnboundFS v0.1.0-alpha.2",
            body: "Fixes USB eject edge case",
            draft: false,
            prerelease: true,
            htmlURL: "https://github.com/ish4ra/UnboundFS/releases/tag/v0.1.0-alpha.2",
            assets: [
                GitHubReleaseAsset(
                    name: "UnboundFS-0.1.0-alpha.2-macOS-arm64.dmg",
                    browserDownloadURL: "https://github.com/ish4ra/UnboundFS/releases/download/v0.1.0-alpha.2/UnboundFS-0.1.0-alpha.2-macOS-arm64.dmg",
                    size: 5_000_000
                ),
                GitHubReleaseAsset(
                    name: "UnboundFS-0.1.0-alpha.2-macOS-arm64.dmg.sha256",
                    browserDownloadURL: "https://github.com/ish4ra/UnboundFS/releases/download/v0.1.0-alpha.2/UnboundFS-0.1.0-alpha.2-macOS-arm64.dmg.sha256",
                    size: 120
                )
            ]
        )

        let draftRelease = GitHubReleaseRecord(
            tagName: "v9.9.9",
            draft: true,
            prerelease: false,
            htmlURL: "https://github.com/ish4ra/UnboundFS/releases/tag/v9.9.9",
            assets: betaRelease.assets
        )

        // Beta channel picks v0.1.0-alpha.2 and ignores draft v9.9.9
        let betaPick = UpdateFeedSelector.selectLatestUpdate(
            from: [draftRelease, betaRelease],
            currentVersion: current,
            channel: .beta,
            architecture: "arm64"
        )
        XCTAssertEqual(betaPick?.tagName, "v0.1.0-alpha.2")

        // Stable channel skips prerelease v0.1.0-alpha.2
        let stablePick = UpdateFeedSelector.selectLatestUpdate(
            from: [draftRelease, betaRelease],
            currentVersion: current,
            channel: .stable,
            architecture: "arm64"
        )
        XCTAssertNil(stablePick)
    }

    func testUpdateFeedSelectorRejectsMissingChecksumOrUntrustedHost() throws {
        let current = try XCTUnwrap(SemanticVersion(parsing: "0.1.0-alpha.1"))

        let missingSha = GitHubReleaseRecord(
            tagName: "v0.1.0",
            draft: false,
            prerelease: false,
            htmlURL: "https://github.com/ish4ra/UnboundFS/releases/tag/v0.1.0",
            assets: [
                GitHubReleaseAsset(
                    name: "UnboundFS-0.1.0-macOS-arm64.dmg",
                    browserDownloadURL: "https://github.com/ish4ra/UnboundFS/releases/download/v0.1.0/UnboundFS-0.1.0-macOS-arm64.dmg",
                    size: 5_000_000
                )
            ]
        )
        XCTAssertNil(UpdateFeedSelector.selectLatestUpdate(from: [missingSha], currentVersion: current, channel: .stable))

        let untrustedHost = GitHubReleaseRecord(
            tagName: "v0.1.0",
            draft: false,
            prerelease: false,
            htmlURL: "https://github.com/ish4ra/UnboundFS/releases/tag/v0.1.0",
            assets: [
                GitHubReleaseAsset(
                    name: "UnboundFS-0.1.0-macOS-arm64.dmg",
                    browserDownloadURL: "https://evil.example.com/UnboundFS.dmg",
                    size: 5_000_000
                ),
                GitHubReleaseAsset(
                    name: "UnboundFS-0.1.0-macOS-arm64.dmg.sha256",
                    browserDownloadURL: "https://evil.example.com/UnboundFS.dmg.sha256",
                    size: 120
                )
            ]
        )
        XCTAssertNil(UpdateFeedSelector.selectLatestUpdate(from: [untrustedHost], currentVersion: current, channel: .stable))
    }

    func testChecksumParserAndStreamingSHA256() throws {
        let digest = PureSHA256.hexDigest(of: Data("abc".utf8))
        XCTAssertEqual(digest, "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")

        let shaFileText = "\(digest)  UnboundFS-0.1.0-alpha.2-macOS-arm64.dmg\n"
        XCTAssertEqual(
            UpdateChecksumParser.parseExpectedSHA256(from: shaFileText, expectedFileName: "UnboundFS-0.1.0-alpha.2-macOS-arm64.dmg"),
            digest
        )
        XCTAssertNil(
            UpdateChecksumParser.parseExpectedSHA256(from: shaFileText, expectedFileName: "other.dmg")
        )

        // Verify streaming file hashing matches in-memory hashing
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("ubfs-sha-\(UUID().uuidString).bin")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let payload = Data(repeating: 0x5A, count: 200_000)
        try payload.write(to: tmp)
        XCTAssertEqual(try PureSHA256.hexDigest(ofFileAt: tmp.path, chunkSize: 16_384), PureSHA256.hexDigest(of: payload))
    }

    func testDiagnosticsLoggerRingBufferAndReportBuilder() {
        let logger = DiagnosticsLogger(maxEntries: 10)
        for i in 1...15 {
            logger.record(category: "test", message: "event-\(i)")
        }
        let entries = logger.snapshot()
        XCTAssertEqual(entries.count, 10)
        XCTAssertEqual(entries.first?.message, "event-6")
        XCTAssertEqual(entries.last?.message, "event-15")

        let report = DiagnosticsReportBuilder.buildReport(
            appVersion: "0.1.0-alpha.1",
            osVersion: "macOS 15.6.1",
            architecture: "arm64",
            updateChannel: .beta,
            drives: [],
            activeReadWriteMounts: [:],
            entries: entries,
            openMacFUSELogTail: "openmacfuse ready"
        )
        XCTAssertTrue(report.contains("0.1.0-alpha.1"))
        XCTAssertTrue(report.contains("event-15"))
        XCTAssertTrue(report.contains("openmacfuse ready"))
    }
}
