// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation

/// Status of UnboundFS's persistent local macOS code-signing identity.
///
/// Ad-hoc signed macOS apps (`codesign --sign -`) produce a per-build `cdhash`
/// designated requirement, causing macOS TCC to revoke Full Disk Access on every update.
/// Signing with a persistent local self-signed Code Signing certificate pins the
/// designated requirement to `identifier "io.github.ish4ra.UnboundFS" and certificate leaf = H"<sha1>"`,
/// which remains byte-identical across all future in-app updates.
public enum PersistentSigningStatus: Sendable, Equatable {
    /// No local signing identity is configured; app is ad-hoc signed.
    case adHoc
    /// Persistent local certificate exists in Keychain and this running bundle is signed with it.
    case active(certificateSHA1: String)
    /// Persistent local certificate exists in Keychain, but this app bundle is still ad-hoc
    /// (or signed with a different identity) and should be re-signed once.
    case identityExistsNeedsResign(certificateSHA1: String)

    public var isActive: Bool {
        if case .active = self { return true }
        return false
    }

    public var certificateSHA1: String? {
        switch self {
        case .adHoc:
            return nil
        case .active(let sha1), .identityExistsNeedsResign(let sha1):
            return sha1
        }
    }
}

/// Pure, cross-platform parser & requirement builder for persistent local macOS code signing.
public enum PersistentSigningParser {
    public static let defaultCommonName = "UnboundFS Local Signing"
    public static let defaultBundleIdentifier = "io.github.ish4ra.UnboundFS"

    /// Validates a 40-character hexadecimal SHA-1 certificate fingerprint and normalizes to lowercase.
    public static func normalizeSHA1(_ raw: String) -> String? {
        let cleaned = raw
            .replacingOccurrences(of: ":", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard cleaned.count == 40,
              cleaned.unicodeScalars.allSatisfy({ scalar in
                  let v = scalar.value
                  return (v >= 0x30 && v <= 0x39) || (v >= 0x61 && v <= 0x66)
              }) else {
            return nil
        }
        return cleaned
    }

    /// Parses `security find-identity -p codesigning` output and returns the normalized 40-hex
    /// SHA-1 hash for the first identity matching `"<commonName>"`, or `nil`.
    public static func extractIdentitySHA1(
        from securityOutput: String,
        commonName: String = defaultCommonName
    ) -> String? {
        let quotedTarget = "\"\(commonName)\""
        for rawLine in securityOutput.components(separatedBy: .newlines) {
            guard rawLine.contains(quotedTarget) else { continue }
            // Example: `  1) 0123456789ABCDEF0123456789ABCDEF01234567 "UnboundFS Local Signing" (CSSMERR_TP_NOT_TRUSTED)`
            for token in rawLine.split(whereSeparator: { $0 == " " || $0 == "\t" }) {
                if let sha1 = normalizeSHA1(String(token)) {
                    return sha1
                }
            }
        }
        return nil
    }

    /// Parses `codesign -d -r - <app>` output and extracts the pinned leaf certificate SHA-1
    /// (`certificate leaf = H"<40-hex>"`), returning `nil` if the bundle uses an ad-hoc `cdhash`.
    public static func extractDesignatedLeafSHA1(from codesignOutput: String) -> String? {
        // Look for `certificate leaf = H"<40-hex>"` (case-insensitive on hex).
        let marker = "certificate leaf = H\""
        guard let markerRange = codesignOutput.range(of: marker) else {
            return nil
        }
        let after = codesignOutput[markerRange.upperBound...]
        guard let endQuote = after.firstIndex(of: "\"") else {
            return nil
        }
        let candidate = String(after[..<endQuote])
        return normalizeSHA1(candidate)
    }

    /// Parses `openssl x509 -noout -fingerprint -sha1` output (`SHA1 Fingerprint=AA:BB:...`).
    public static func extractOpenSSLSHA1Fingerprint(from opensslOutput: String) -> String? {
        for rawLine in opensslOutput.components(separatedBy: .newlines) {
            if let eq = rawLine.firstIndex(of: "=") {
                let rhs = String(rawLine[rawLine.index(after: eq)...])
                if let sha1 = normalizeSHA1(rhs) {
                    return sha1
                }
            }
        }
        return nil
    }

    /// Builds the exact stable macOS `codesign --requirements` expression pinning TCC
    /// attribution to Bundle Identifier + persistent certificate leaf hash (never `cdhash`).
    public static func buildDesignatedRequirement(
        bundleIdentifier: String = defaultBundleIdentifier,
        leafSHA1: String
    ) -> String? {
        guard let normalized = normalizeSHA1(leafSHA1) else {
            return nil
        }
        return "=designated => identifier \"\(bundleIdentifier)\" and certificate leaf = H\"\(normalized)\""
    }
}
