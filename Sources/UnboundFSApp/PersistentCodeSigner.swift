// SPDX-License-Identifier: GPL-2.0-or-later

#if os(macOS)
import Foundation
import UnboundFSCore

enum PersistentCodeSignerError: Error, CustomStringConvertible {
    case notRunningFromWritableAppBundle
    case opensslFailed(String)
    case keychainSetupFailed(String)
    case fingerprintParseFailed
    case signingFailed(String)
    case verificationFailed(String)
    case stagingFailed(String)

    var description: String {
        switch self {
        case .notRunningFromWritableAppBundle:
            return "Move UnboundFS.app into /Applications first before enabling Persistent App Identity."
        case .opensslFailed(let detail):
            return "Could not generate local code-signing certificate: \(detail)"
        case .keychainSetupFailed(let detail):
            return "Could not configure UnboundFS local signing keychain: \(detail)"
        case .fingerprintParseFailed:
            return "Could not read SHA-1 fingerprint of generated signing certificate."
        case .signingFailed(let detail):
            return "Could not sign UnboundFS.app with local identity: \(detail)"
        case .verificationFailed(let detail):
            return "Signed UnboundFS.app failed verification: \(detail)"
        case .stagingFailed(let detail):
            return "Could not stage UnboundFS.app for atomic relaunch: \(detail)"
        }
    }
}

/// Manages a dedicated per-Mac local self-signed Code Signing identity (`UnboundFS Local Signing`)
/// stored in an isolated keychain (`~/Library/Application Support/UnboundFS/UnboundFS-Signing.keychain-db`)
/// with `codesign:` key partition access so:
///   1. macOS TCC (Full Disk Access) pins to `identifier "io.github.ish4ra.UnboundFS" and certificate leaf = H"<sha1>"`
///      instead of per-build ad-hoc `cdhash`, preserving Full Disk Access across EVERY future update.
///   2. The user's personal `login.keychain-db` is never modified and zero Keychain Access popups appear.
///   3. Removal is 100% clean (simply deletes the isolated keychain directory).
struct PersistentCodeSigner: Sendable {
    let commonName: String
    let bundleIdentifier: String
    let storageDirPath: String

    init(
        commonName: String = PersistentSigningParser.defaultCommonName,
        bundleIdentifier: String = PersistentSigningParser.defaultBundleIdentifier,
        storageDirPath: String = NSHomeDirectory() + "/Library/Application Support/UnboundFS/signing"
    ) {
        self.commonName = commonName
        self.bundleIdentifier = bundleIdentifier
        self.storageDirPath = storageDirPath
    }

    var keychainPath: String {
        URL(fileURLWithPath: storageDirPath)
            .appendingPathComponent("UnboundFS-Signing.keychain-db").path
    }

    private var keychainPassPath: String {
        URL(fileURLWithPath: storageDirPath)
            .appendingPathComponent("keychain.pass").path
    }

    // MARK: - Status Inspection

    /// Returns the 40-hex lowercase SHA-1 fingerprint of the existing `"UnboundFS Local Signing"`
    /// identity in UnboundFS's isolated signing keychain, or `nil` if not created yet.
    func findExistingIdentitySHA1() -> String? {
        guard FileManager.default.fileExists(atPath: keychainPath) else {
            return nil
        }
        guard let result = try? runTool("/usr/bin/security", args: [
            "find-identity", "-p", "codesigning", keychainPath
        ]), result.exitCode == 0 else {
            return nil
        }
        return PersistentSigningParser.extractIdentitySHA1(from: result.stdout, commonName: commonName)
    }

    /// Checks whether the given `.app` bundle's designated requirement is pinned to the local
    /// persistent certificate (not an ad-hoc per-build `cdhash`).
    func currentStatus(forAppAt appPath: String = Bundle.main.bundlePath) -> PersistentSigningStatus {
        guard let identitySHA1 = findExistingIdentitySHA1() else {
            return .adHoc
        }

        if let reqOut = try? runTool("/usr/bin/codesign", args: ["-d", "-r", "-", appPath]),
           reqOut.exitCode == 0 {
            let combined = reqOut.stdout + "\n" + reqOut.stderr
            if let appLeaf = PersistentSigningParser.extractDesignatedLeafSHA1(from: combined),
               appLeaf == identitySHA1 {
                return .active(certificateSHA1: identitySHA1)
            }
        }

        return .identityExistsNeedsResign(certificateSHA1: identitySHA1)
    }

    // MARK: - Identity Provisioning & Signing

    /// Returns the existing local signing identity SHA-1 or generates a new 20-year 2048-bit RSA
    /// Code Signing certificate via Apple's built-in `/usr/bin/openssl` and imports it into
    /// UnboundFS's isolated keychain with `codesign:` partition permissions (zero Keychain popups).
    func ensureLocalSigningIdentity() throws -> String {
        if let existing = findExistingIdentitySHA1(),
           FileManager.default.fileExists(atPath: keychainPassPath) {
            return existing
        }

        let fm = FileManager.default
        try fm.createDirectory(atPath: storageDirPath, withIntermediateDirectories: true)
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: storageDirPath)

        // Clean any partial prior keychain before recreating.
        if fm.fileExists(atPath: keychainPath) {
            _ = try? runTool("/usr/bin/security", args: ["delete-keychain", keychainPath])
            try? fm.removeItem(atPath: keychainPath)
        }

        let kcPassword = UUID().uuidString.replacingOccurrences(of: "-", with: "")
            + UUID().uuidString.replacingOccurrences(of: "-", with: "")
        try Data(kcPassword.utf8).write(to: URL(fileURLWithPath: keychainPassPath), options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: keychainPassPath)

        let createRes = try runTool("/usr/bin/security", args: [
            "create-keychain", "-p", kcPassword, keychainPath
        ])
        guard createRes.exitCode == 0 else {
            throw PersistentCodeSignerError.keychainSetupFailed(createRes.stderr)
        }

        _ = try? runTool("/usr/bin/security", args: ["set-keychain-settings", keychainPath])

        let unlockRes = try runTool("/usr/bin/security", args: [
            "unlock-keychain", "-p", kcPassword, keychainPath
        ])
        guard unlockRes.exitCode == 0 else {
            throw PersistentCodeSignerError.keychainSetupFailed(unlockRes.stderr)
        }

        let tempDir = fm.temporaryDirectory.appendingPathComponent("unboundfs-cert-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        let configFile = tempDir.appendingPathComponent("openssl.cnf")
        let keyFile = tempDir.appendingPathComponent("key.pem")
        let certFile = tempDir.appendingPathComponent("cert.pem")
        let p12File = tempDir.appendingPathComponent("identity.p12")

        let opensslConfig = """
        [req]
        distinguished_name = req_dn
        x509_extensions = v3_codesign
        prompt = no

        [req_dn]
        CN = \(commonName)

        [v3_codesign]
        basicConstraints = critical, CA:FALSE
        keyUsage = critical, digitalSignature
        extendedKeyUsage = critical, codeSigning
        """
        try opensslConfig.write(to: configFile, atomically: true, encoding: .utf8)

        let genRes = try runTool("/usr/bin/openssl", args: [
            "req", "-x509", "-newkey", "rsa:2048", "-nodes",
            "-keyout", keyFile.path,
            "-out", certFile.path,
            "-days", "7300",
            "-sha256",
            "-config", configFile.path
        ])
        guard genRes.exitCode == 0 else {
            throw PersistentCodeSignerError.opensslFailed(genRes.stderr)
        }

        let fpRes = try runTool("/usr/bin/openssl", args: [
            "x509", "-in", certFile.path, "-noout", "-fingerprint", "-sha1"
        ])
        guard fpRes.exitCode == 0,
              let sha1 = PersistentSigningParser.extractOpenSSLSHA1Fingerprint(from: fpRes.stdout) else {
            throw PersistentCodeSignerError.fingerprintParseFailed
        }

        let p12Password = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        let p12Res = try runTool("/usr/bin/openssl", args: [
            "pkcs12", "-export",
            "-inkey", keyFile.path,
            "-in", certFile.path,
            "-out", p12File.path,
            "-passout", "pass:\(p12Password)",
            "-name", commonName
        ])
        guard p12Res.exitCode == 0 else {
            throw PersistentCodeSignerError.opensslFailed(p12Res.stderr)
        }

        let importRes = try runTool("/usr/bin/security", args: [
            "import", p12File.path,
            "-k", keychainPath,
            "-P", p12Password,
            "-T", "/usr/bin/codesign",
            "-T", "/usr/bin/security",
            "-A"
        ])
        guard importRes.exitCode == 0 else {
            throw PersistentCodeSignerError.keychainSetupFailed(importRes.stderr)
        }

        let partRes = try runTool("/usr/bin/security", args: [
            "set-key-partition-list",
            "-S", "apple-tool:,apple:,codesign:",
            "-s",
            "-k", kcPassword,
            keychainPath
        ])
        guard partRes.exitCode == 0 else {
            throw PersistentCodeSignerError.keychainSetupFailed(partRes.stderr)
        }

        return findExistingIdentitySHA1() ?? sha1
    }

    /// Unlocks UnboundFS's isolated signing keychain, signs nested helpers and the outer `.app`
    /// bundle with the persistent certificate and explicit stable designated requirement, and
    /// strictly verifies the resulting bundle.
    func signAppBundle(at appPath: String, certificateSHA1: String) throws {
        guard let normalized = PersistentSigningParser.normalizeSHA1(certificateSHA1),
              let requirement = PersistentSigningParser.buildDesignatedRequirement(
                  bundleIdentifier: bundleIdentifier,
                  leafSHA1: normalized
              ) else {
            throw PersistentCodeSignerError.fingerprintParseFailed
        }

        if let kcPassword = try? String(contentsOfFile: keychainPassPath, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !kcPassword.isEmpty {
            _ = try? runTool("/usr/bin/security", args: [
                "unlock-keychain", "-p", kcPassword, keychainPath
            ])
        }

        // Temporarily prepend UnboundFS's isolated keychain to the user search list so
        // Security.framework resolves the local signing identity cleanly, then restore.
        let originalKeychains = currentUserKeychains()
        if !originalKeychains.contains(keychainPath) {
            _ = try? runTool("/usr/bin/security", args: ["list-keychains", "-d", "user", "-s", keychainPath] + originalKeychains)
        }
        defer {
            if !originalKeychains.isEmpty && !originalKeychains.contains(keychainPath) {
                _ = try? runTool("/usr/bin/security", args: ["list-keychains", "-d", "user", "-s"] + originalKeychains)
            }
        }

        // Remove any downloaded quarantine attributes before local signing.
        _ = try? runTool("/usr/bin/xattr", args: ["-dr", "com.apple.quarantine", appPath])

        // 1. Sign nested Mach-O helper binaries first so each keeps its own identifier.
        let fm = FileManager.default
        let binDir = URL(fileURLWithPath: appPath).appendingPathComponent("Contents/Resources/bin", isDirectory: true)
        for helperName in ["unboundfs-inspect", "ntfs-3g"] {
            let helperPath = binDir.appendingPathComponent(helperName).path
            if fm.fileExists(atPath: helperPath) {
                let helperSign = try runTool("/usr/bin/codesign", args: [
                    "--force",
                    "--sign", normalized.uppercased(),
                    "--keychain", keychainPath,
                    helperPath
                ])
                guard helperSign.exitCode == 0 else {
                    throw PersistentCodeSignerError.signingFailed("Helper \(helperName): \(helperSign.stderr)")
                }
            }
        }

        // 2. Sign the outer .app bundle with explicit stable designated requirement (zero cdhash).
        let signRes = try runTool("/usr/bin/codesign", args: [
            "--force",
            "--sign", normalized.uppercased(),
            "--keychain", keychainPath,
            "--requirements", requirement,
            appPath
        ])
        guard signRes.exitCode == 0 else {
            throw PersistentCodeSignerError.signingFailed(signRes.stderr)
        }

        let verifyRes = try runTool("/usr/bin/codesign", args: [
            "--verify", "--deep", "--strict", appPath
        ])
        guard verifyRes.exitCode == 0 else {
            throw PersistentCodeSignerError.verificationFailed(verifyRes.stderr)
        }

        let reqRes = try runTool("/usr/bin/codesign", args: ["-d", "-r", "-", appPath])
        let combined = reqRes.stdout + "\n" + reqRes.stderr
        guard reqRes.exitCode == 0,
              PersistentSigningParser.extractDesignatedLeafSHA1(from: combined) == normalized else {
            throw PersistentCodeSignerError.verificationFailed("Designated requirement did not pin to certificate leaf \(normalized).")
        }
    }

    private func currentUserKeychains() -> [String] {
        guard let res = try? runTool("/usr/bin/security", args: ["list-keychains", "-d", "user"]),
              res.exitCode == 0 else {
            return []
        }
        return res.stdout
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "\"")) }
            .filter { !$0.isEmpty }
    }

    /// Safely stages a copy of the currently running `UnboundFS.app`, signs it with the persistent
    /// local certificate, verifies it, and launches the atomic swap-and-relaunch helper so Apple Silicon
    /// never kills the running process mid-sign.
    func stageSignAndRelaunchCurrentApp() throws -> String {
        let currentAppURL = Bundle.main.bundleURL
        let parentDir = currentAppURL.deletingLastPathComponent()
        let fm = FileManager.default
        guard currentAppURL.pathExtension == "app",
              fm.isWritableFile(atPath: parentDir.path) else {
            throw PersistentCodeSignerError.notRunningFromWritableAppBundle
        }

        let sha1 = try ensureLocalSigningIdentity()

        let stagedApp = parentDir.appendingPathComponent(".UnboundFS-resign-\(UUID().uuidString).app")
        let copyRes = try runTool("/usr/bin/ditto", args: [currentAppURL.path, stagedApp.path])
        guard copyRes.exitCode == 0 else {
            try? fm.removeItem(at: stagedApp)
            throw PersistentCodeSignerError.stagingFailed(copyRes.stderr)
        }

        do {
            Self.applySavedIconPreferenceIfPresent(toAppAt: stagedApp.path)
            try signAppBundle(at: stagedApp.path, certificateSHA1: sha1)
        } catch {
            try? fm.removeItem(at: stagedApp)
            throw error
        }

        try InAppUpdater.launchDetachedSwapAndRelaunch(
            currentAppPath: currentAppURL.path,
            stagedNewAppPath: stagedApp.path,
            cleanupDirPath: "",
            currentPID: ProcessInfo.processInfo.processIdentifier
        )

        return sha1
    }

    // MARK: - Code-Sign-Safe Bundled App Icon Switching

    /// Reads the `CFBundleIconFile` key from the given `.app` bundle's `Info.plist`.
    static func currentBundleIconFile(forAppAt appPath: String) -> String? {
        let plistURL = URL(fileURLWithPath: appPath).appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plistURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] else {
            return nil
        }
        return plist["CFBundleIconFile"] as? String
    }

    /// Updates `CFBundleIconFile` inside a staged `.app` bundle's `Info.plist` when the target
    /// `.icns` file exists in `Contents/Resources/` (zero resource forks or FinderInfo detritus).
    static func setBundleIconFile(_ iconName: String, forAppAt appPath: String) throws {
        let appURL = URL(fileURLWithPath: appPath)
        let icnsURL = appURL.appendingPathComponent("Contents/Resources/\(iconName).icns")
        guard FileManager.default.fileExists(atPath: icnsURL.path) else {
            return
        }
        let plistURL = appURL.appendingPathComponent("Contents/Info.plist")
        let data = try Data(contentsOf: plistURL)
        guard var plist = try PropertyListSerialization.propertyList(
            from: data,
            options: [.mutableContainersAndLeaves],
            format: nil
        ) as? [String: Any] else {
            return
        }
        plist["CFBundleIconFile"] = iconName
        let updated = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try updated.write(to: plistURL, options: .atomic)
    }

    /// Applies the user's saved Light/Dark Shear icon preference to a staged `.app` bundle
    /// right before persistent re-signing (used by both 1-time signing and `InAppUpdater`).
    static func applySavedIconPreferenceIfPresent(toAppAt appPath: String) {
        let iconName = AppIconManager.resolveSavedVariantFromDefaults().bundleIconFileName
        try? setBundleIconFile(iconName, forAppAt: appPath)
    }

    /// Atomically switches the running `.app` bundle's `CFBundleIconFile` (`AppIcon` vs
    /// `AppIcon-dark`) and re-signs the staged copy with the active Persistent App Identity so
    /// Finder / Applications / Launchpad display the chosen icon while `codesign --verify --deep --strict`
    /// remains 100% valid and Full Disk Access is never reset.
    ///
    /// Returns `true` if the `.app` bundle on disk was updated, or `false` if already up to date
    /// or if Persistent App Identity is not active (ad-hoc bundles are never mutated).
    func applyBundledIconToCurrentApp(iconName: String) throws -> Bool {
        let currentAppURL = Bundle.main.bundleURL
        let parentDir = currentAppURL.deletingLastPathComponent()
        let fm = FileManager.default

        guard currentAppURL.pathExtension == "app",
              fm.isWritableFile(atPath: parentDir.path),
              fm.fileExists(atPath: currentAppURL.appendingPathComponent("Contents/Resources/\(iconName).icns").path) else {
            return false
        }

        if Self.currentBundleIconFile(forAppAt: currentAppURL.path) == iconName {
            return false
        }

        guard case .active(let sha1) = currentStatus(forAppAt: currentAppURL.path) else {
            return false
        }

        let stagedApp = parentDir.appendingPathComponent(".UnboundFS-icon-\(UUID().uuidString).app")
        let copyRes = try runTool("/usr/bin/ditto", args: [currentAppURL.path, stagedApp.path])
        guard copyRes.exitCode == 0 else {
            try? fm.removeItem(at: stagedApp)
            throw PersistentCodeSignerError.stagingFailed(copyRes.stderr)
        }

        do {
            try Self.setBundleIconFile(iconName, forAppAt: stagedApp.path)
            try signAppBundle(at: stagedApp.path, certificateSHA1: sha1)
            _ = try fm.replaceItemAt(currentAppURL, withItemAt: stagedApp, backupItemName: nil, options: [])
        } catch {
            try? fm.removeItem(at: stagedApp)
            throw error
        }

        // Notify Finder & LaunchServices so Applications / Spotlight refresh the icon immediately.
        _ = try? runTool("/usr/bin/touch", args: [currentAppURL.path])
        let lsregister = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
        if fm.isExecutableFile(atPath: lsregister) {
            _ = try? runTool(lsregister, args: ["-f", currentAppURL.path])
        }

        return true
    }

    /// Cleanly removes UnboundFS's isolated signing keychain and password file.
    func removeLocalSigningIdentity() throws {
        if FileManager.default.fileExists(atPath: keychainPath) {
            _ = try? runTool("/usr/bin/security", args: ["delete-keychain", keychainPath])
        }
        try? FileManager.default.removeItem(atPath: storageDirPath)
    }

    // MARK: - Helpers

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
}
#endif
