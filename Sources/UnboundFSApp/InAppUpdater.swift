// SPDX-License-Identifier: GPL-2.0-or-later

#if os(macOS)
import AppKit
import Foundation
import UnboundFSCore

/// Status of the native GitHub Releases in-app updater.
enum UpdateState: Equatable {
    case idle
    case checking
    case upToDate(checkedAt: Date)
    case updateAvailable(AvailableUpdate)
    case downloading(version: String, progressMessage: String)
    case installing(version: String)
    case readyInFinder(dmgPath: String, message: String)
    case failed(String)
}

enum InAppUpdaterError: Error, CustomStringConvertible {
    case httpFailure(statusCode: Int)
    case untrustedDownloadURL(String)
    case invalidChecksumFile
    case checksumMismatch(expected: String, actual: String)
    case dmgAttachFailed(String)
    case missingAppInsideDMG
    case signatureCheckFailed(String)
    case copyStagingFailed(String)

    var description: String {
        switch self {
        case .httpFailure(let code):
            return "GitHub Releases returned HTTP \(code)."
        case .untrustedDownloadURL(let url):
            return "Blocked download from untrusted host: \(url)"
        case .invalidChecksumFile:
            return "Release SHA-256 checksum file could not be parsed."
        case .checksumMismatch(let expected, let actual):
            return "SHA-256 mismatch! Expected \(expected.prefix(12))…, got \(actual.prefix(12))…. Update aborted."
        case .dmgAttachFailed(let detail):
            return "Could not mount update DMG: \(detail)"
        case .missingAppInsideDMG:
            return "Downloaded DMG does not contain UnboundFS.app."
        case .signatureCheckFailed(let detail):
            return "Downloaded UnboundFS.app failed integrity verification: \(detail)"
        case .copyStagingFailed(let detail):
            return "Could not stage updated app bundle: \(detail)"
        }
    }
}

/// Native, zero-dependency, SHA-256-verified GitHub Releases self-updater for UnboundFS.
///
/// Works seamlessly on ad-hoc signed macOS Apple Silicon builds without requiring
/// a paid Apple Developer Program certificate, while keeping Stable and Beta channels distinct.
struct InAppUpdater: Sendable {
    static let releasesAPIURL = URL(string: "https://api.github.com/repos/ish4ra/UnboundFS/releases?per_page=20")!

    static var currentAppVersionString: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "0.1.0-alpha.1"
    }

    static var currentVersion: SemanticVersion {
        SemanticVersion(parsing: currentAppVersionString) ?? SemanticVersion(major: 0, minor: 1, patch: 0, prerelease: ["alpha", "1"])
    }

    static var currentArchitecture: String {
        #if arch(arm64)
        return "arm64"
        #elseif arch(x86_64)
        return "x86_64"
        #else
        return "arm64"
        #endif
    }

    func checkForUpdate(channel: UpdateChannel) async throws -> AvailableUpdate? {
        var request = URLRequest(url: Self.releasesAPIURL)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("UnboundFS/\(Self.currentAppVersionString)", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 20

        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw InAppUpdaterError.httpFailure(statusCode: http.statusCode)
        }

        let releases = try JSONDecoder().decode([GitHubReleaseRecord].self, from: data)
        return UpdateFeedSelector.selectLatestUpdate(
            from: releases,
            currentVersion: Self.currentVersion,
            channel: channel,
            architecture: Self.currentArchitecture
        )
    }

    enum InstallOutcome: Equatable {
        case relaunchingNow
        case openedVerifiedDMG(path: String)
    }

    /// Downloads the update DMG + `.sha256`, verifies exact SHA-256, checks `codesign`,
    /// and either performs an atomic in-place bundle swap + relaunch or opens the verified DMG in Finder.
    func downloadVerifyAndInstall(
        update: AvailableUpdate,
        onStatus: @escaping @Sendable (String) -> Void
    ) async throws -> InstallOutcome {
        guard UpdateFeedSelector.isTrustedDownloadURL(update.dmgDownloadURL),
              let dmgURL = URL(string: update.dmgDownloadURL) else {
            throw InAppUpdaterError.untrustedDownloadURL(update.dmgDownloadURL)
        }
        guard UpdateFeedSelector.isTrustedDownloadURL(update.sha256DownloadURL),
              let shaURL = URL(string: update.sha256DownloadURL) else {
            throw InAppUpdaterError.untrustedDownloadURL(update.sha256DownloadURL)
        }

        let workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("unboundfs-update-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)

        onStatus("Downloading SHA-256 checksum…")
        let (shaData, shaResp) = try await downloadBytes(from: shaURL)
        if let http = shaResp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw InAppUpdaterError.httpFailure(statusCode: http.statusCode)
        }
        let shaText = String(decoding: shaData, as: UTF8.self)
        guard let expectedSHA = UpdateChecksumParser.parseExpectedSHA256(from: shaText, expectedFileName: update.dmgFileName) else {
            throw InAppUpdaterError.invalidChecksumFile
        }

        onStatus("Downloading \(update.dmgFileName)…")
        let (tempFileURL, dmgResp) = try await downloadFile(from: dmgURL)
        if let http = dmgResp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw InAppUpdaterError.httpFailure(statusCode: http.statusCode)
        }

        let localDMG = workDir.appendingPathComponent(update.dmgFileName)
        if FileManager.default.fileExists(atPath: localDMG.path) {
            try FileManager.default.removeItem(at: localDMG)
        }
        try FileManager.default.moveItem(at: tempFileURL, to: localDMG)

        onStatus("Verifying SHA-256 checksum…")
        let actualSHA = try PureSHA256.hexDigest(ofFileAt: localDMG.path)
        guard actualSHA == expectedSHA else {
            try? FileManager.default.removeItem(at: workDir)
            throw InAppUpdaterError.checksumMismatch(expected: expectedSHA, actual: actualSHA)
        }

        // Only attempt in-place bundle replacement when running from a writable `.app` bundle.
        let currentAppURL = Bundle.main.bundleURL
        let parentDir = currentAppURL.deletingLastPathComponent()
        let isWritableAppBundle = currentAppURL.pathExtension == "app"
            && FileManager.default.isWritableFile(atPath: parentDir.path)

        guard isWritableAppBundle else {
            NSWorkspace.shared.open(localDMG)
            return .openedVerifiedDMG(path: localDMG.path)
        }

        onStatus("Mounting and verifying UnboundFS.app…")
        let mountDir = workDir.appendingPathComponent("mnt", isDirectory: true)
        try FileManager.default.createDirectory(at: mountDir, withIntermediateDirectories: true)

        let attach = try runTool("/usr/bin/hdiutil", args: [
            "attach", "-nobrowse", "-readonly", "-mountpoint", mountDir.path, localDMG.path
        ])
        guard attach.exitCode == 0 else {
            throw InAppUpdaterError.dmgAttachFailed(attach.stderr)
        }

        defer {
            _ = try? runTool("/usr/bin/hdiutil", args: ["detach", "-quiet", mountDir.path])
        }

        let sourceApp = mountDir.appendingPathComponent("UnboundFS.app")
        guard FileManager.default.fileExists(atPath: sourceApp.path) else {
            throw InAppUpdaterError.missingAppInsideDMG
        }

        let verifySign = try runTool("/usr/bin/codesign", args: [
            "--verify", "--deep", "--strict", sourceApp.path
        ])
        guard verifySign.exitCode == 0 else {
            throw InAppUpdaterError.signatureCheckFailed(verifySign.stderr)
        }

        onStatus("Staging updated app bundle…")
        let stagedNewApp = parentDir.appendingPathComponent(".UnboundFS-update-\(UUID().uuidString).app")
        let copyResult = try runTool("/usr/bin/ditto", args: [sourceApp.path, stagedNewApp.path])
        guard copyResult.exitCode == 0 else {
            try? FileManager.default.removeItem(at: stagedNewApp)
            throw InAppUpdaterError.copyStagingFailed(copyResult.stderr)
        }

        // Detach DMG explicitly before launching the swap helper.
        _ = try? runTool("/usr/bin/hdiutil", args: ["detach", "-quiet", mountDir.path])

        onStatus("Installing update and relaunching…")
        try launchDetachedSwapAndRelaunch(
            currentAppPath: currentAppURL.path,
            stagedNewAppPath: stagedNewApp.path,
            cleanupDirPath: workDir.path,
            currentPID: ProcessInfo.processInfo.processIdentifier
        )

        return .relaunchingNow
    }

    // MARK: - Helpers

    private func downloadBytes(from url: URL) async throws -> (Data, URLResponse) {
        var req = URLRequest(url: url)
        req.setValue("UnboundFS/\(Self.currentAppVersionString)", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 30
        return try await URLSession.shared.data(for: req)
    }

    private func downloadFile(from url: URL) async throws -> (URL, URLResponse) {
        var req = URLRequest(url: url)
        req.setValue("UnboundFS/\(Self.currentAppVersionString)", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 180
        return try await URLSession.shared.download(for: req)
    }

    private func runTool(_ executable: String, args: [String]) throws -> (exitCode: Int32, stdout: String, stderr: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = args
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        try process.run()
        process.waitUntilExit()
        let out = String(decoding: outPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let err = String(decoding: errPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        return (process.terminationStatus, out, err)
    }

    /// Spawns a detached POSIX shell helper that waits for the current app process to exit,
    /// atomically swaps the staged `.app` into place (rolling back on failure), and relaunches.
    private func launchDetachedSwapAndRelaunch(
        currentAppPath: String,
        stagedNewAppPath: String,
        cleanupDirPath: String,
        currentPID: Int32
    ) throws {
        let script = """
        PID="$1"
        TARGET="$2"
        STAGED="$3"
        CLEANUP="$4"
        BACKUP="${TARGET}.old-$$"

        # Wait up to 15 seconds for current UnboundFS process to exit cleanly
        i=0
        while kill -0 "$PID" 2>/dev/null && [ "$i" -lt 75 ]; do
            sleep 0.2
            i=$((i + 1))
        done

        if mv "$TARGET" "$BACKUP"; then
            if mv "$STAGED" "$TARGET"; then
                rm -rf "$BACKUP" "$CLEANUP"
                /usr/bin/open -n "$TARGET"
                exit 0
            else
                mv "$BACKUP" "$TARGET" 2>/dev/null || true
            fi
        fi
        rm -rf "$STAGED" "$CLEANUP"
        exit 1
        """

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script, "unboundfs-swap", String(currentPID), currentAppPath, stagedNewAppPath, cleanupDirPath]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
    }
}
#endif
