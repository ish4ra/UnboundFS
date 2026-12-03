// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation

/// Supported or detected filesystem families for UnboundFS.
public enum FilesystemKind: String, Codable, Sendable, Equatable {
    case ntfs
    case bitLocker
    case unknown
}

/// Effective or requested mount access mode.
public enum MountMode: String, Codable, Sendable, Equatable {
    case readOnly
    case readWrite
}

/// Mount policy applied when mounting a volume.
///
/// UnboundFS strictly defaults to read-only mounts; write access requires
/// both explicit user opt-in and an `.eligibleForReadWrite` safety verdict.
public struct MountPolicy: Codable, Sendable, Equatable {
    public let requestedMode: MountMode
    public let allowForceWrite: Bool

    public static let `default` = MountPolicy(requestedMode: .readOnly, allowForceWrite: false)

    public init(requestedMode: MountMode = .readOnly, allowForceWrite: Bool = false) {
        self.requestedMode = requestedMode
        self.allowForceWrite = allowForceWrite
    }

    /// Resolves the actual mount mode allowed for a given safety report.
    /// Returns `nil` when mounting must be refused entirely.
    public func resolvedMountMode(for report: VolumeSafetyReport) -> MountMode? {
        switch report.verdict {
        case .refused:
            return nil
        case .forcedReadOnly:
            return .readOnly
        case .eligibleForReadWrite:
            return requestedMode
        }
    }
}

/// Outcome of pre-mount safety inspection.
public enum SafetyVerdict: String, Codable, Sendable, Equatable {
    /// Volume passed all read-only safety gates and may be opted into read/write.
    case eligibleForReadWrite
    /// Volume may only be mounted read-only due to one or more safety concerns.
    case forcedReadOnly
    /// Volume must not be mounted by the NTFS backend (e.g., BitLocker or invalid/corrupt header).
    case refused
}

/// Specific machine-readable safety gate trigger.
public enum SafetyReasonCode: String, Codable, Sendable, Equatable {
    case fullDiskAccessRequired
    case deviceBusy
    case imageUnreadable
    case truncatedImage
    case notNTFSVolume
    case bitLockerEncrypted
    case invalidBootSector
    case outOfBoundsMetadata
    case corruptedMetadata
    case dirtyVolume
    case windowsHibernated
    case recoverableJournalV1
    case uncleanJournal
    case volumeUpgradePending
}

/// Detailed safety finding attached to a `VolumeSafetyReport`.
public struct SafetyReason: Codable, Sendable, Equatable {
    public let code: SafetyReasonCode
    public let summary: String
    public let remediation: String

    public init(code: SafetyReasonCode, summary: String, remediation: String) {
        self.code = code
        self.summary = summary
        self.remediation = remediation
    }
}

/// Detected state of `hiberfil.sys` in the NTFS root directory.
public enum HibernationState: String, Codable, Sendable, Equatable {
    case notPresent
    case inactive
    case active
    case unreadable
}

/// Detected state of the NTFS `$LogFile` journal.
public enum JournalState: String, Codable, Sendable, Equatable {
    case clean
    case unclean
    case uninitialized
    case unreadable
}

/// Non-sensitive structural metadata parsed from an inspected volume.
public struct VolumeMetadata: Codable, Sendable, Equatable {
    public let oemID: String
    public let volumeLabel: String?
    public let volumeSerialHex: String?
    public let bytesPerSector: UInt32
    public let clusterSize: UInt32
    public let mftRecordSize: UInt32
    public let indexBlockSize: UInt32
    public let totalSectors: UInt64
    public let mftClusterNumber: UInt64
    public let ntfsVersion: String?
    public let volumeFlags: UInt16?
    public let hibernationState: HibernationState
    public let journalState: JournalState

    public init(
        oemID: String,
        volumeLabel: String? = nil,
        volumeSerialHex: String? = nil,
        bytesPerSector: UInt32,
        clusterSize: UInt32,
        mftRecordSize: UInt32,
        indexBlockSize: UInt32,
        totalSectors: UInt64,
        mftClusterNumber: UInt64,
        ntfsVersion: String? = nil,
        volumeFlags: UInt16? = nil,
        hibernationState: HibernationState = .notPresent,
        journalState: JournalState = .unreadable
    ) {
        self.oemID = oemID
        self.volumeLabel = volumeLabel
        self.volumeSerialHex = volumeSerialHex
        self.bytesPerSector = bytesPerSector
        self.clusterSize = clusterSize
        self.mftRecordSize = mftRecordSize
        self.indexBlockSize = indexBlockSize
        self.totalSectors = totalSectors
        self.mftClusterNumber = mftClusterNumber
        self.ntfsVersion = ntfsVersion
        self.volumeFlags = volumeFlags
        self.hibernationState = hibernationState
        self.journalState = journalState
    }
}

/// Complete, serializable result of a strictly read-only volume safety inspection.
public struct VolumeSafetyReport: Codable, Sendable, Equatable {
    public let targetPath: String
    public let imageSizeBytes: UInt64
    public let filesystem: FilesystemKind
    public let verdict: SafetyVerdict
    public let defaultMountPolicy: MountPolicy
    public let reasons: [SafetyReason]
    public let metadata: VolumeMetadata?

    public init(
        targetPath: String,
        imageSizeBytes: UInt64,
        filesystem: FilesystemKind,
        verdict: SafetyVerdict,
        defaultMountPolicy: MountPolicy = .default,
        reasons: [SafetyReason],
        metadata: VolumeMetadata?
    ) {
        self.targetPath = targetPath
        self.imageSizeBytes = imageSizeBytes
        self.filesystem = filesystem
        self.verdict = verdict
        self.defaultMountPolicy = defaultMountPolicy
        self.reasons = reasons
        self.metadata = metadata
    }

    /// Returns `true` only when the volume is NTFS, has zero hard safety blockers
    /// (dirty bit, active hibernation, BitLocker, v2.0 cached journal, or metadata corruption),
    /// and the sole finding is a recoverable Windows Quick-Removal v1.1 `$LogFile`.
    public var isRecoverableV1JournalOnly: Bool {
        filesystem == .ntfs
            && verdict == .forcedReadOnly
            && !reasons.isEmpty
            && reasons.allSatisfy { $0.code == .recoverableJournalV1 }
    }
}

/// Backend-agnostic contract for strictly read-only volume safety inspection.
public protocol VolumeInspecting: Sendable {
    func inspect(imagePath: String) -> VolumeSafetyReport
}

/// Backend-agnostic identifier for future mount implementations (OpenMacFUSE, FSKit, ReadOnlyCompanion).
public enum MountBackendKind: String, Codable, Sendable, Equatable {
    case openMacFUSE
    case fskit
    case readOnlyCompanion
}

/// Backend-agnostic contract for mounting and safely unmounting volumes in later phases.
public protocol MountBackend: Sendable {
    var kind: MountBackendKind { get }
    var supportsReadWrite: Bool { get }
    func mount(deviceOrImagePath: String, mountPoint: String, policy: MountPolicy, report: VolumeSafetyReport) throws
    func unmount(mountPoint: String) throws
}
