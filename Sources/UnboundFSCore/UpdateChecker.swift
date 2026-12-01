// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation

/// Distinct update channels keeping stable and beta/pre-release tracks separate.
public enum UpdateChannel: String, Codable, Sendable, Equatable, CaseIterable {
    case stable
    case beta

    public var displayName: String {
        switch self {
        case .stable:
            return "Stable"
        case .beta:
            return "Beta (Pre-Releases)"
        }
    }

    /// Pre-release builds default to `.beta` so early testers receive fixes automatically;
    /// stable releases default to `.stable`.
    public static func defaultChannel(for version: SemanticVersion) -> UpdateChannel {
        version.isPrerelease ? .beta : .stable
    }
}

/// Subset of the GitHub Releases API JSON schema needed for in-app update checks.
public struct GitHubReleaseAsset: Codable, Sendable, Equatable {
    public let name: String
    public let browserDownloadURL: String
    public let size: UInt64

    enum CodingKeys: String, CodingKey {
        case name
        case browserDownloadURL = "browser_download_url"
        case size
    }

    public init(name: String, browserDownloadURL: String, size: UInt64) {
        self.name = name
        self.browserDownloadURL = browserDownloadURL
        self.size = size
    }
}

public struct GitHubReleaseRecord: Codable, Sendable, Equatable {
    public let tagName: String
    public let name: String?
    public let body: String?
    public let draft: Bool
    public let prerelease: Bool
    public let htmlURL: String
    public let publishedAt: String?
    public let assets: [GitHubReleaseAsset]

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case name
        case body
        case draft
        case prerelease
        case htmlURL = "html_url"
        case publishedAt = "published_at"
        case assets
    }

    public init(
        tagName: String,
        name: String? = nil,
        body: String? = nil,
        draft: Bool = false,
        prerelease: Bool = false,
        htmlURL: String,
        publishedAt: String? = nil,
        assets: [GitHubReleaseAsset]
    ) {
        self.tagName = tagName
        self.name = name
        self.body = body
        self.draft = draft
        self.prerelease = prerelease
        self.htmlURL = htmlURL
        self.publishedAt = publishedAt
        self.assets = assets
    }
}

/// Verified candidate update ready to be downloaded and SHA-256 validated.
public struct AvailableUpdate: Codable, Sendable, Equatable {
    public let version: SemanticVersion
    public let tagName: String
    public let title: String
    public let releaseNotes: String
    public let isPrerelease: Bool
    public let releasePageURL: String
    public let dmgFileName: String
    public let dmgDownloadURL: String
    public let sha256DownloadURL: String
    public let dmgSizeBytes: UInt64

    public init(
        version: SemanticVersion,
        tagName: String,
        title: String,
        releaseNotes: String,
        isPrerelease: Bool,
        releasePageURL: String,
        dmgFileName: String,
        dmgDownloadURL: String,
        sha256DownloadURL: String,
        dmgSizeBytes: UInt64
    ) {
        self.version = version
        self.tagName = tagName
        self.title = title
        self.releaseNotes = releaseNotes
        self.isPrerelease = isPrerelease
        self.releasePageURL = releasePageURL
        self.dmgFileName = dmgFileName
        self.dmgDownloadURL = dmgDownloadURL
        self.sha256DownloadURL = sha256DownloadURL
        self.dmgSizeBytes = dmgSizeBytes
    }
}

/// Pure, deterministic selector filtering GitHub Releases by channel, SemVer,
/// architecture (`arm64` / `x86_64`), HTTPS GitHub origin, and mandatory `.sha256` companion asset.
public enum UpdateFeedSelector {
    private static let allowedHosts: Set<String> = [
        "github.com",
        "objects.githubusercontent.com",
        "release-assets.githubusercontent.com"
    ]

    public static func selectLatestUpdate(
        from releases: [GitHubReleaseRecord],
        currentVersion: SemanticVersion,
        channel: UpdateChannel,
        architecture: String = "arm64"
    ) -> AvailableUpdate? {
        var best: AvailableUpdate?

        for release in releases {
            if release.draft {
                continue
            }
            guard let version = SemanticVersion(parsing: release.tagName) else {
                continue
            }
            let isPre = release.prerelease || version.isPrerelease
            if channel == .stable && isPre {
                continue
            }
            guard version > currentVersion else {
                continue
            }

            // Require a matching architecture DMG (or universal DMG) AND its exact .sha256 companion.
            guard let dmgAsset = findMatchingDMGAsset(in: release.assets, architecture: architecture),
                  let shaAsset = release.assets.first(where: { $0.name == "\(dmgAsset.name).sha256" }) else {
                continue
            }

            guard isTrustedDownloadURL(dmgAsset.browserDownloadURL),
                  isTrustedDownloadURL(shaAsset.browserDownloadURL) else {
                continue
            }

            let candidate = AvailableUpdate(
                version: version,
                tagName: release.tagName,
                title: release.name?.isEmpty == false ? release.name! : release.tagName,
                releaseNotes: release.body ?? "",
                isPrerelease: isPre,
                releasePageURL: release.htmlURL,
                dmgFileName: dmgAsset.name,
                dmgDownloadURL: dmgAsset.browserDownloadURL,
                sha256DownloadURL: shaAsset.browserDownloadURL,
                dmgSizeBytes: dmgAsset.size
            )

            if let currentBest = best {
                if candidate.version > currentBest.version {
                    best = candidate
                }
            } else {
                best = candidate
            }
        }

        return best
    }

    public static func isTrustedDownloadURL(_ rawURL: String) -> Bool {
        guard let url = URL(string: rawURL),
              url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased() else {
            return false
        }
        return allowedHosts.contains(host)
    }

    private static func findMatchingDMGAsset(
        in assets: [GitHubReleaseAsset],
        architecture: String
    ) -> GitHubReleaseAsset? {
        let archSuffix = "-macOS-\(architecture).dmg"
        if let exact = assets.first(where: { $0.name.hasSuffix(archSuffix) }) {
            return exact
        }
        return assets.first(where: { $0.name.hasSuffix("-macOS-universal.dmg") })
    }
}

/// Parses standard `shasum -a 256` / `sha256sum` output (`<64-hex>  <filename>`).
public enum UpdateChecksumParser {
    public static func parseExpectedSHA256(from text: String, expectedFileName: String) -> String? {
        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }
            let parts = line.split(maxSplits: 1, whereSeparator: { $0 == " " || $0 == "\t" })
            guard let first = parts.first else { continue }
            let digest = String(first).lowercased()
            guard digest.count == 64,
                  digest.unicodeScalars.allSatisfy({
                      ($0.value >= 0x30 && $0.value <= 0x39) || ($0.value >= 0x61 && $0.value <= 0x66)
                  }) else {
                continue
            }
            if parts.count == 2 {
                var fileName = String(parts[1]).trimmingCharacters(in: .whitespaces)
                if fileName.hasPrefix("*") {
                    fileName.removeFirst()
                }
                if fileName == expectedFileName || URL(fileURLWithPath: fileName).lastPathComponent == expectedFileName {
                    return digest
                }
            } else {
                return digest
            }
        }
        return nil
    }
}
