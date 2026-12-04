// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation

/// Per-drive user opt-in rule allowing UnboundFS to automatically run safety checks
/// and enable Read/Write whenever this specific external NTFS volume is re-plugged.
///
/// Safety invariant:
/// - New/unknown drives are NEVER auto-enabled without explicit user opt-in.
/// - Even remembered drives ALWAYS pass strict read-only safety checks (BitLocker,
///   dirty `$Volume`, active `hiberfil.sys`, `$LogFile v2.0`, corrupt MFT remain hard-blocked).
public struct RememberedDriveRule: Codable, Sendable, Equatable {
    public let identityKey: String
    public let volumeName: String
    public let totalBytes: UInt64?
    public let allowRecoverableV1Journal: Bool
    public let rememberedAt: Date

    public init(
        identityKey: String,
        volumeName: String,
        totalBytes: UInt64? = nil,
        allowRecoverableV1Journal: Bool,
        rememberedAt: Date = Date()
    ) {
        self.identityKey = identityKey
        self.volumeName = volumeName
        self.totalBytes = totalBytes
        self.allowRecoverableV1Journal = allowRecoverableV1Journal
        self.rememberedAt = rememberedAt
    }
}

/// Pure, cross-platform collection of user-approved auto-mount external NTFS drives.
public struct AutoMountDriveStore: Codable, Sendable, Equatable {
    public private(set) var rulesByIdentity: [String: RememberedDriveRule]

    public init(rulesByIdentity: [String: RememberedDriveRule] = [:]) {
        self.rulesByIdentity = rulesByIdentity
    }

    public var count: Int {
        rulesByIdentity.count
    }

    public var allRulesSorted: [RememberedDriveRule] {
        rulesByIdentity.values.sorted { lhs, rhs in
            lhs.volumeName.localizedCaseInsensitiveCompare(rhs.volumeName) == .orderedAscending
        }
    }

    public func rule(for drive: DetectedDrive) -> RememberedDriveRule? {
        // 1. Exact identity key match (UUID or vol:name:bytes).
        if let exact = rulesByIdentity[drive.persistentIdentityKey] {
            return exact
        }

        // 2. Fallback match by normalized volume name + compatible capacity when one side
        //    lacked a Disk Arbitration UUID (e.g., transient mount / recovered FUSE mount)
        //    or when mediaSize vs volumeTotalCapacityKey differed slightly.
        let driveName = Self.normalizedVolumeName(drive.volumeName)
        guard !Self.isGenericPlaceholderName(driveName) else {
            return nil
        }

        for candidate in rulesByIdentity.values {
            let candidateName = Self.normalizedVolumeName(candidate.volumeName)
            guard candidateName == driveName else { continue }

            // If both have explicit UUIDs and they differ, they are definitely two distinct disks.
            if drive.persistentIdentityKey.hasPrefix("uuid:"),
               candidate.identityKey.hasPrefix("uuid:"),
               drive.persistentIdentityKey != candidate.identityKey {
                continue
            }

            if Self.capacitiesCompatible(drive.totalBytes, candidate.totalBytes) {
                return candidate
            }
        }
        return nil
    }

    public func isRemembered(_ drive: DetectedDrive) -> Bool {
        rule(for: drive) != nil
    }

    public mutating func remember(
        drive: DetectedDrive,
        allowRecoverableV1Journal: Bool,
        now: Date = Date()
    ) {
        let existing = rule(for: drive)
        let existingV1 = existing?.allowRecoverableV1Journal ?? false

        // If upgrading a fallback `vol:` entry to a stronger `uuid:` entry, replace the old key cleanly.
        if let existing, existing.identityKey != drive.persistentIdentityKey,
           drive.persistentIdentityKey.hasPrefix("uuid:") {
            rulesByIdentity.removeValue(forKey: existing.identityKey)
        }

        let rule = RememberedDriveRule(
            identityKey: drive.persistentIdentityKey,
            volumeName: drive.volumeName,
            totalBytes: drive.totalBytes ?? existing?.totalBytes,
            allowRecoverableV1Journal: allowRecoverableV1Journal || existingV1,
            rememberedAt: now
        )
        rulesByIdentity[drive.persistentIdentityKey] = rule
    }

    public mutating func forget(drive: DetectedDrive) {
        if let matched = rule(for: drive) {
            rulesByIdentity.removeValue(forKey: matched.identityKey)
        }
        rulesByIdentity.removeValue(forKey: drive.persistentIdentityKey)
    }

    public mutating func forget(identityKey: String) {
        rulesByIdentity.removeValue(forKey: identityKey)
    }

    public mutating func forgetAll() {
        rulesByIdentity.removeAll()
    }

    public func encodeJSONData() -> Data? {
        try? JSONEncoder().encode(self)
    }

    public static func decode(from data: Data) -> AutoMountDriveStore {
        (try? JSONDecoder().decode(AutoMountDriveStore.self, from: data)) ?? AutoMountDriveStore()
    }

    private static func normalizedVolumeName(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func isGenericPlaceholderName(_ normalized: String) -> Bool {
        normalized.isEmpty || normalized.hasPrefix("ntfs volume (") || normalized == "untitled"
    }

    private static func capacitiesCompatible(_ a: UInt64?, _ b: UInt64?) -> Bool {
        guard let a, let b, a > 0, b > 0 else {
            return true
        }
        let hi = max(a, b)
        let lo = min(a, b)
        // Allow up to 5% difference between raw partition mediaSize and filesystem total capacity.
        return Double(hi - lo) / Double(hi) <= 0.05
    }
}
