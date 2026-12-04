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
    public let allowRecoverableV1Journal: Bool
    public let rememberedAt: Date

    public init(
        identityKey: String,
        volumeName: String,
        allowRecoverableV1Journal: Bool,
        rememberedAt: Date = Date()
    ) {
        self.identityKey = identityKey
        self.volumeName = volumeName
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
        if let exact = rulesByIdentity[drive.persistentIdentityKey] {
            return exact
        }
        // Fallback match if the drive was remembered while UUID was unavailable (e.g. recovered FUSE mount)
        // and later re-attached with a Disk Arbitration UUID, or vice versa.
        let fallbackKey = "vol:\(drive.volumeName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()):\(drive.totalBytes ?? 0)"
        if let fallback = rulesByIdentity[fallbackKey] {
            return fallback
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
        let existingV1 = rule(for: drive)?.allowRecoverableV1Journal ?? false
        let rule = RememberedDriveRule(
            identityKey: drive.persistentIdentityKey,
            volumeName: drive.volumeName,
            allowRecoverableV1Journal: allowRecoverableV1Journal || existingV1,
            rememberedAt: now
        )
        rulesByIdentity[drive.persistentIdentityKey] = rule
    }

    public mutating func forget(drive: DetectedDrive) {
        rulesByIdentity.removeValue(forKey: drive.persistentIdentityKey)
        let fallbackKey = "vol:\(drive.volumeName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()):\(drive.totalBytes ?? 0)"
        rulesByIdentity.removeValue(forKey: fallbackKey)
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
}
