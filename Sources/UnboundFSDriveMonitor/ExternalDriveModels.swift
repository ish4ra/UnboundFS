// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation
import UnboundFSCore

/// Representation of an external drive partition observed via Disk Arbitration.
public struct DetectedDrive: Identifiable, Codable, Sendable, Equatable {
    /// BSD partition identifier (for example, `disk4s1`).
    public let id: String
    /// Parent whole-disk BSD identifier (for example, `disk4`).
    public let wholeDiskBSDName: String
    /// User-visible volume name (or fallback label when unnamed).
    public let volumeName: String
    /// Raw OS-reported filesystem kind (for example, `ntfs`, `exfat`, `apfs`).
    public let filesystemKindName: String
    /// Current mount point path if mounted (for example, `/Volumes/WINDOWS_DATA`).
    public let mountPoint: String?
    /// Whether macOS reports the device as internal (internal disks are excluded from external listings).
    public let isInternal: Bool
    /// Whether the media is removable or ejectable.
    public let isRemovable: Bool
    /// Whether the media is reported writable at the hardware/partition level.
    public let isMediaWritable: Bool
    /// Total partition capacity in bytes, if reported.
    public let totalBytes: UInt64?
    /// Available free space in bytes, if mounted and readable.
    public let availableBytes: UInt64?
    /// Optional hardware volume UUID reported by macOS Disk Arbitration (stable across BSD number changes).
    public let volumeUUID: String?
    /// Optional read-only safety report from `NTFSVolumeInspector`.
    public let safetyReport: VolumeSafetyReport?
    /// Plain-language note when raw pre-mount inspection requires elevated privileges.
    public let inspectionNote: String?

    public var isNTFS: Bool {
        filesystemKindName.lowercased() == "ntfs"
    }

    public var isMounted: Bool {
        mountPoint != nil
    }

    public var rawDevicePath: String {
        "/dev/r\(id)"
    }

    /// Stable cross-plug identity key for remembering per-drive auto-mount preferences,
    /// independent of dynamic BSD partition numbers (`disk4s1` -> `disk5s1`).
    public var persistentIdentityKey: String {
        if let uuid = volumeUUID?.trimmingCharacters(in: .whitespacesAndNewlines), !uuid.isEmpty {
            return "uuid:\(uuid.uppercased())"
        }
        let normalizedName = volumeName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return "vol:\(normalizedName):\(totalBytes ?? 0)"
    }

    public init(
        id: String,
        wholeDiskBSDName: String,
        volumeName: String,
        filesystemKindName: String,
        mountPoint: String? = nil,
        isInternal: Bool = false,
        isRemovable: Bool = true,
        isMediaWritable: Bool = true,
        totalBytes: UInt64? = nil,
        availableBytes: UInt64? = nil,
        volumeUUID: String? = nil,
        safetyReport: VolumeSafetyReport? = nil,
        inspectionNote: String? = nil
    ) {
        self.id = id
        self.wholeDiskBSDName = wholeDiskBSDName
        self.volumeName = volumeName
        self.filesystemKindName = filesystemKindName
        self.mountPoint = mountPoint
        self.isInternal = isInternal
        self.isRemovable = isRemovable
        self.isMediaWritable = isMediaWritable
        self.totalBytes = totalBytes
        self.availableBytes = availableBytes
        self.volumeUUID = volumeUUID
        self.safetyReport = safetyReport
        self.inspectionNote = inspectionNote
    }
}

/// High-level safety status badge presented in the menu bar UI.
public enum DriveSafetyBadge: String, Codable, Sendable, Equatable {
    case readyReadOnly
    case protectedReadOnly
    case refusedEncrypted
    case needsElevationToInspect
    case unknown
}

/// Plain-language diagnostics presentation derived from `DetectedDrive` or `VolumeSafetyReport`.
public struct DriveDiagnosticsSummary: Sendable, Equatable {
    public let badge: DriveSafetyBadge
    public let badgeTitle: String
    public let headline: String
    public let detail: String

    public init(badge: DriveSafetyBadge, badgeTitle: String, headline: String, detail: String) {
        self.badge = badge
        self.badgeTitle = badgeTitle
        self.headline = headline
        self.detail = detail
    }
}

/// Converts low-level `VolumeSafetyReport` findings into clear, non-technical user explanations.
public enum DriveDiagnosticsPresenter {
    public static func summarize(drive: DetectedDrive) -> DriveDiagnosticsSummary {
        if let report = drive.safetyReport {
            return summarize(report: report)
        }
        if let note = drive.inspectionNote, !note.isEmpty {
            return DriveDiagnosticsSummary(
                badge: .needsElevationToInspect,
                badgeTitle: "Read-Only (macOS)",
                headline: "Mounted read-only by macOS",
                detail: note
            )
        }
        return DriveDiagnosticsSummary(
            badge: .unknown,
            badgeTitle: "Read-Only",
            headline: "Safety inspection not yet run",
            detail: "UnboundFS defaults to read-only access until pre-mount safety checks complete."
        )
    }

    public static func summarize(report: VolumeSafetyReport) -> DriveDiagnosticsSummary {
        switch report.verdict {
        case .eligibleForReadWrite:
            return DriveDiagnosticsSummary(
                badge: .readyReadOnly,
                badgeTitle: "Safe · Read-Only Default",
                headline: "Passed all NTFS safety checks",
                detail: "No dirty flag, active Fast Startup, or unclean journal found. Volumes stay read-only until you explicitly click Enable R/W."
            )

        case .refused:
            if report.reasons.contains(where: { $0.code == .fullDiskAccessRequired }) {
                return DriveDiagnosticsSummary(
                    badge: .needsElevationToInspect,
                    badgeTitle: "Full Disk Access Needed",
                    headline: "macOS Full Disk Access is required",
                    detail: "Enable UnboundFS in System Settings → Privacy & Security → Full Disk Access, quit and reopen UnboundFS, then try again."
                )
            }
            if report.reasons.contains(where: { $0.code == .deviceBusy }) {
                return DriveDiagnosticsSummary(
                    badge: .protectedReadOnly,
                    badgeTitle: "Drive Busy",
                    headline: "Drive is currently in use",
                    detail: "Close any open Finder windows or apps using this drive and try again."
                )
            }
            if report.reasons.contains(where: { $0.code == .bitLockerEncrypted }) {
                return DriveDiagnosticsSummary(
                    badge: .refusedEncrypted,
                    badgeTitle: "BitLocker Encrypted",
                    headline: "Cannot mount BitLocker volume",
                    detail: "This partition is encrypted with Windows BitLocker (-FVE-FS-). Unlock or decrypt it on Windows before using it on macOS."
                )
            }
            let first = report.reasons.first
            return DriveDiagnosticsSummary(
                badge: .refusedEncrypted,
                badgeTitle: "Mount Refused",
                headline: first?.summary ?? "Volume failed structural validation",
                detail: first?.remediation ?? "Verify the partition image or disk health on Windows."
            )

        case .forcedReadOnly:
            if report.reasons.contains(where: { $0.code == .windowsHibernated }) {
                return DriveDiagnosticsSummary(
                    badge: .protectedReadOnly,
                    badgeTitle: "Protected Read-Only",
                    headline: "Windows Fast Startup or hibernation is active",
                    detail: "Shut down Windows completely (disable Fast Startup) before writing. UnboundFS never deletes hiberfil.sys."
                )
            }
            if report.reasons.contains(where: { $0.code == .dirtyVolume }) {
                return DriveDiagnosticsSummary(
                    badge: .protectedReadOnly,
                    badgeTitle: "Protected Read-Only",
                    headline: "Drive is marked dirty by Windows",
                    detail: "Connect this drive to a Windows PC and run chkdsk before enabling write access."
                )
            }
            if report.isRecoverableV1JournalOnly {
                return DriveDiagnosticsSummary(
                    badge: .protectedReadOnly,
                    badgeTitle: "Quick-Removal Journal",
                    headline: "Unclosed Windows USB journal (v1.1) detected",
                    detail: "No dirty flag or Fast Startup found. Safely eject on Windows, or click 'Recover & Enable R/W' to let ntfs-3g recover the v1.1 journal."
                )
            }
            if report.reasons.contains(where: { $0.code == .uncleanJournal || $0.code == .recoverableJournalV1 }) {
                return DriveDiagnosticsSummary(
                    badge: .protectedReadOnly,
                    badgeTitle: "Protected Read-Only",
                    headline: "NTFS journal ($LogFile) is not clean",
                    detail: "UnboundFS never auto-resets Windows Fast Startup / cached journals. Safely eject or repair the volume on Windows first."
                )
            }
            let first = report.reasons.first
            return DriveDiagnosticsSummary(
                badge: .protectedReadOnly,
                badgeTitle: "Protected Read-Only",
                headline: first?.summary ?? "Write access blocked for data safety",
                detail: first?.remediation ?? "Run chkdsk on Windows before enabling writes."
            )
        }
    }

    public static func formatByteCount(_ bytes: UInt64) -> String {
        let units = ["B", "KB", "MB", "GB", "TB"]
        var value = Double(bytes)
        var unitIndex = 0
        while value >= 1000.0 && unitIndex < units.count - 1 {
            value /= 1000.0
            unitIndex += 1
        }
        if unitIndex == 0 {
            return "\(bytes) B"
        }
        return String(format: "%.1f %@", value, units[unitIndex])
    }
}

/// Pure, cross-platform parser for Disk Arbitration `DADiskCopyDescription` properties.
public struct DiskArbitrationDescription: Sendable, Equatable {
    public let bsdName: String?
    public let volumeName: String?
    public let volumeKind: String?
    public let mountPath: String?
    public let mediaSize: UInt64?
    public let availableBytes: UInt64?
    public let volumeUUID: String?
    public let isInternal: Bool
    public let isRemovable: Bool
    public let isWritable: Bool
    public let isWholeDisk: Bool

    public init(
        bsdName: String?,
        volumeName: String?,
        volumeKind: String?,
        mountPath: String?,
        mediaSize: UInt64?,
        availableBytes: UInt64? = nil,
        volumeUUID: String? = nil,
        isInternal: Bool,
        isRemovable: Bool,
        isWritable: Bool,
        isWholeDisk: Bool
    ) {
        self.bsdName = bsdName
        self.volumeName = volumeName
        self.volumeKind = volumeKind
        self.mountPath = mountPath
        self.mediaSize = mediaSize
        self.availableBytes = availableBytes
        self.volumeUUID = volumeUUID
        self.isInternal = isInternal
        self.isRemovable = isRemovable
        self.isWritable = isWritable
        self.isWholeDisk = isWholeDisk
    }
}

public enum DiskArbitrationDescriptionParser {
    /// Parses a Disk Arbitration description into a `DetectedDrive` when it represents
    /// an external NTFS partition. Internal system drives and whole-disk containers are filtered out.
    public static func parseExternalNTFSDrive(from desc: DiskArbitrationDescription) -> DetectedDrive? {
        guard !desc.isInternal, !desc.isWholeDisk else {
            return nil
        }
        guard let bsdName = desc.bsdName, !bsdName.isEmpty else {
            return nil
        }
        guard let kind = desc.volumeKind, kind.lowercased() == "ntfs" else {
            return nil
        }

        let cleanName: String
        if let rawName = desc.volumeName?.trimmingCharacters(in: .whitespacesAndNewlines), !rawName.isEmpty {
            cleanName = rawName
        } else {
            cleanName = "NTFS Volume (\(bsdName))"
        }

        return DetectedDrive(
            id: bsdName,
            wholeDiskBSDName: wholeDiskName(from: bsdName),
            volumeName: cleanName,
            filesystemKindName: kind.lowercased(),
            mountPoint: desc.mountPath,
            isInternal: desc.isInternal,
            isRemovable: desc.isRemovable,
            isMediaWritable: desc.isWritable,
            totalBytes: desc.mediaSize,
            availableBytes: desc.availableBytes,
            volumeUUID: desc.volumeUUID
        )
    }

    /// Extracts the parent whole-disk BSD name from a partition BSD name (`disk4s1` -> `disk4`).
    public static func wholeDiskName(from bsdName: String) -> String {
        guard bsdName.hasPrefix("disk") else { return bsdName }
        let suffix = bsdName.dropFirst(4)
        if let sliceIndex = suffix.firstIndex(of: "s") {
            return "disk" + suffix[..<sliceIndex]
        }
        return bsdName
    }
}

/// Errors produced during safe unmount / eject operations.
public enum DriveMonitorError: Error, Equatable, CustomStringConvertible {
    case diskNotFound(bsdName: String)
    case unmountFailed(detail: String)
    case ejectFailed(detail: String)
    case unsupportedPlatform

    public var description: String {
        switch self {
        case .diskNotFound(let bsdName):
            return "Disk '\(bsdName)' is no longer connected."
        case .unmountFailed(let detail):
            return "Could not safely unmount volume (close any open files or Finder windows first): \(detail)"
        case .ejectFailed(let detail):
            return "Volume unmounted, but ejecting the drive failed: \(detail)"
        case .unsupportedPlatform:
            return "Disk Arbitration monitoring is available only on macOS."
        }
    }
}

/// Abstraction over live external drive monitoring and safe ejection.
public protocol DriveMonitoring: AnyObject, Sendable {
    func startMonitoring(onChange: @escaping @Sendable ([DetectedDrive]) -> Void)
    func stopMonitoring()
    func refreshNow() -> [DetectedDrive]
    func safeEject(drive: DetectedDrive) async throws
}
