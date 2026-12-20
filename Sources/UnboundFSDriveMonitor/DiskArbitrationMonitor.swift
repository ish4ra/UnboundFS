// SPDX-License-Identifier: GPL-2.0-or-later

#if os(macOS)
import DiskArbitration
import Foundation
import NTFSVolumeInspector
import UnboundFSCore

/// Live macOS external NTFS drive monitor backed by Apple's Disk Arbitration framework.
///
/// Observes external drive attach/detach/description events on a background queue,
/// excludes internal system disks, runs strictly read-only inspection where accessible,
/// and performs non-destructive unmount + eject (never force-unmounting open files).
public final class DiskArbitrationMonitor: DriveMonitoring, @unchecked Sendable {
    private let queue = DispatchQueue(label: "io.github.ish4ra.UnboundFS.DiskArbitration", qos: .utility)
    private let stateLock = NSLock()
    private let inspector: any VolumeInspecting

    private var session: DASession?
    private var drivesByBSD: [String: DetectedDrive] = [:]
    private var onChangeHandler: (@Sendable ([DetectedDrive]) -> Void)?

    public init(inspector: any VolumeInspecting = NTFSVolumeInspector()) {
        self.inspector = inspector
    }

    deinit {
        stopMonitoring()
    }

    public func startMonitoring(onChange: @escaping @Sendable ([DetectedDrive]) -> Void) {
        stateLock.lock()
        self.onChangeHandler = onChange
        if session != nil {
            let current = sortedDrivesLocked()
            stateLock.unlock()
            onChange(current)
            return
        }

        guard let newSession = DASessionCreate(kCFAllocatorDefault) else {
            stateLock.unlock()
            return
        }
        self.session = newSession
        stateLock.unlock()

        let context = Unmanaged.passUnretained(self).toOpaque()

        DARegisterDiskAppearedCallback(newSession, nil, { disk, ctx in
            guard let ctx else { return }
            let monitor = Unmanaged<DiskArbitrationMonitor>.fromOpaque(ctx).takeUnretainedValue()
            monitor.handleDiskAppearedOrChanged(disk)
        }, context)

        DARegisterDiskDescriptionChangedCallback(newSession, nil, nil, { disk, _, ctx in
            guard let ctx else { return }
            let monitor = Unmanaged<DiskArbitrationMonitor>.fromOpaque(ctx).takeUnretainedValue()
            monitor.handleDiskAppearedOrChanged(disk)
        }, context)

        DARegisterDiskDisappearedCallback(newSession, nil, { disk, ctx in
            guard let ctx else { return }
            let monitor = Unmanaged<DiskArbitrationMonitor>.fromOpaque(ctx).takeUnretainedValue()
            monitor.handleDiskDisappeared(disk)
        }, context)

        DASessionSetDispatchQueue(newSession, queue)

        // Trigger initial snapshot for already-mounted external volumes.
        let initial = refreshNow()
        onChange(initial)
    }

    public func stopMonitoring() {
        stateLock.lock()
        let activeSession = session
        session = nil
        onChangeHandler = nil
        stateLock.unlock()

        if let activeSession {
            DASessionSetDispatchQueue(activeSession, nil)
        }
    }

    public func refreshNow() -> [DetectedDrive] {
        // Enumerate currently mounted volumes and look up their Disk Arbitration descriptions.
        let keys: [URLResourceKey] = [
            .volumeNameKey,
            .volumeIsInternalKey,
            .volumeIsRemovableKey,
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityKey
        ]
        let mountedURLs = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: keys,
            options: [.skipHiddenVolumes]
        ) ?? []

        guard let lookupSession = DASessionCreate(kCFAllocatorDefault) else {
            stateLock.lock()
            let current = sortedDrivesLocked()
            stateLock.unlock()
            return current
        }

        var discovered: [String: DetectedDrive] = [:]
        for url in mountedURLs {
            if let disk = DADiskCreateFromVolumePath(kCFAllocatorDefault, lookupSession, url as CFURL),
               let parsed = parseAndInspect(disk: disk) {
                discovered[parsed.id] = parsed
            }
        }

        stateLock.lock()
        // Merge with any unmounted external NTFS partitions observed by live callbacks whose
        // underlying /dev/<bsd> device node is still physically attached.
        let fm = FileManager.default
        for (bsd, existing) in drivesByBSD where discovered[bsd] == nil && !existing.isMounted {
            if fm.fileExists(atPath: "/dev/\(bsd)") {
                discovered[bsd] = existing
            }
        }
        drivesByBSD = discovered
        let snapshot = sortedDrivesLocked()
        let handler = onChangeHandler
        stateLock.unlock()

        handler?(snapshot)
        return snapshot
    }

    public func safeEject(drive: DetectedDrive) async throws {
        guard let actionSession = DASessionCreate(kCFAllocatorDefault) else {
            throw DriveMonitorError.unmountFailed(detail: "Unable to create Disk Arbitration session.")
        }
        DASessionSetDispatchQueue(actionSession, queue)
        defer {
            DASessionSetDispatchQueue(actionSession, nil)
        }

        // 1. Safely unmount the partition first (never using kDADiskUnmountOptionForce).
        if drive.isMounted {
            guard let partitionDisk = DADiskCreateFromBSDName(kCFAllocatorDefault, actionSession, drive.id) else {
                throw DriveMonitorError.diskNotFound(bsdName: drive.id)
            }
            try await performDiskAction(disk: partitionDisk, isEject: false)
        }

        // 2. Safely eject the parent whole disk when removable.
        if drive.isRemovable {
            guard let wholeDisk = DADiskCreateFromBSDName(kCFAllocatorDefault, actionSession, drive.wholeDiskBSDName) else {
                throw DriveMonitorError.diskNotFound(bsdName: drive.wholeDiskBSDName)
            }
            try await performDiskAction(disk: wholeDisk, isEject: true)
        }

        _ = refreshNow()
    }

    // MARK: - Internal Disk Arbitration Callbacks

    private func handleDiskAppearedOrChanged(_ disk: DADisk) {
        guard let bsdPtr = DADiskGetBSDName(disk) else { return }
        let bsdName = String(cString: bsdPtr)

        let parsed = parseAndInspect(disk: disk)

        stateLock.lock()
        if let parsed {
            drivesByBSD[bsdName] = parsed
        } else {
            drivesByBSD.removeValue(forKey: bsdName)
        }
        let snapshot = sortedDrivesLocked()
        let handler = onChangeHandler
        stateLock.unlock()

        handler?(snapshot)
    }

    private func handleDiskDisappeared(_ disk: DADisk) {
        guard let bsdPtr = DADiskGetBSDName(disk) else { return }
        let bsdName = String(cString: bsdPtr)

        stateLock.lock()
        let removed = drivesByBSD.removeValue(forKey: bsdName) != nil
        let snapshot = sortedDrivesLocked()
        let handler = onChangeHandler
        stateLock.unlock()

        if removed {
            handler?(snapshot)
        }
    }

    private func parseAndInspect(disk: DADisk) -> DetectedDrive? {
        guard let rawDict = DADiskCopyDescription(disk) as? [String: Any] else {
            return nil
        }

        let bsdName = rawDict[kDADiskDescriptionMediaBSDNameKey as String] as? String
        let volumeName = rawDict[kDADiskDescriptionVolumeNameKey as String] as? String
        let volumeKind = rawDict[kDADiskDescriptionVolumeKindKey as String] as? String
        let volumeURL = rawDict[kDADiskDescriptionVolumePathKey as String] as? URL
        let mediaSize = (rawDict[kDADiskDescriptionMediaSizeKey as String] as? NSNumber)?.uint64Value
        let isInternal = (rawDict[kDADiskDescriptionDeviceInternalKey as String] as? NSNumber)?.boolValue ?? false
        let isRemovable = (rawDict[kDADiskDescriptionMediaRemovableKey as String] as? NSNumber)?.boolValue ?? false
        let isEjectable = (rawDict[kDADiskDescriptionMediaEjectableKey as String] as? NSNumber)?.boolValue ?? false
        let isWritable = (rawDict[kDADiskDescriptionMediaWritableKey as String] as? NSNumber)?.boolValue ?? true
        let isWhole = (rawDict[kDADiskDescriptionMediaWholeKey as String] as? NSNumber)?.boolValue ?? false

        var availableBytes: UInt64?
        if let volumeURL,
           let values = try? volumeURL.resourceValues(forKeys: [.volumeAvailableCapacityKey]),
           let avail = values.volumeAvailableCapacity, avail >= 0 {
            availableBytes = UInt64(avail)
        }

        var volumeUUID: String?
        if let rawUUID = rawDict[kDADiskDescriptionVolumeUUIDKey as String] {
            let cfVal = rawUUID as CFTypeRef
            if CFGetTypeID(cfVal) == CFUUIDGetTypeID() {
                let cfUUID = unsafeBitCast(cfVal, to: CFUUID.self)
                if let cfStr = CFUUIDCreateString(kCFAllocatorDefault, cfUUID) {
                    volumeUUID = cfStr as String
                }
            } else if let str = rawUUID as? String, !str.isEmpty {
                volumeUUID = str
            }
        }

        let desc = DiskArbitrationDescription(
            bsdName: bsdName,
            volumeName: volumeName,
            volumeKind: volumeKind,
            mountPath: volumeURL?.path,
            mediaSize: mediaSize,
            availableBytes: availableBytes,
            volumeUUID: volumeUUID,
            isInternal: isInternal,
            isRemovable: isRemovable || isEjectable,
            isWritable: isWritable,
            isWholeDisk: isWhole
        )

        guard let baseDrive = DiskArbitrationDescriptionParser.parseExternalNTFSDrive(from: desc) else {
            return nil
        }

        // Attempt strictly read-only inspection if raw device node is readable by the current user.
        if FileManager.default.isReadableFile(atPath: baseDrive.rawDevicePath) {
            let report = inspector.inspect(imagePath: baseDrive.rawDevicePath)
            return DetectedDrive(
                id: baseDrive.id,
                wholeDiskBSDName: baseDrive.wholeDiskBSDName,
                volumeName: baseDrive.volumeName,
                filesystemKindName: baseDrive.filesystemKindName,
                mountPoint: baseDrive.mountPoint,
                isInternal: baseDrive.isInternal,
                isRemovable: baseDrive.isRemovable,
                isMediaWritable: baseDrive.isMediaWritable,
                totalBytes: baseDrive.totalBytes,
                availableBytes: baseDrive.availableBytes,
                volumeUUID: baseDrive.volumeUUID,
                safetyReport: report,
                inspectionNote: nil
            )
        }

        return DetectedDrive(
            id: baseDrive.id,
            wholeDiskBSDName: baseDrive.wholeDiskBSDName,
            volumeName: baseDrive.volumeName,
            filesystemKindName: baseDrive.filesystemKindName,
            mountPoint: baseDrive.mountPoint,
            isInternal: baseDrive.isInternal,
            isRemovable: baseDrive.isRemovable,
            isMediaWritable: baseDrive.isMediaWritable,
            totalBytes: baseDrive.totalBytes,
            availableBytes: baseDrive.availableBytes,
            volumeUUID: baseDrive.volumeUUID,
            safetyReport: nil,
            inspectionNote: "Raw partition inspection of \(baseDrive.rawDevicePath) requires administrator authorization. Safe read-only browsing and eject work immediately."
        )
    }

    private func sortedDrivesLocked() -> [DetectedDrive] {
        drivesByBSD.values.sorted { lhs, rhs in
            if lhs.volumeName != rhs.volumeName {
                return lhs.volumeName.localizedCaseInsensitiveCompare(rhs.volumeName) == .orderedAscending
            }
            return lhs.id < rhs.id
        }
    }

    private final class DissenterBox: @unchecked Sendable {
        let continuation: CheckedContinuation<Void, Error>
        let isEject: Bool

        init(continuation: CheckedContinuation<Void, Error>, isEject: Bool) {
            self.continuation = continuation
            self.isEject = isEject
        }
    }

    private func performDiskAction(disk: DADisk, isEject: Bool) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let box = DissenterBox(continuation: continuation, isEject: isEject)
            let context = Unmanaged.passRetained(box).toOpaque()

            let callback: @convention(c) (DADisk, DADissenter?, UnsafeMutableRawPointer?) -> Void = { _, dissenter, ctx in
                guard let ctx else { return }
                let captured = Unmanaged<DissenterBox>.fromOpaque(ctx).takeRetainedValue()
                if let dissenter {
                    let status = DADissenterGetStatus(dissenter)
                    let message = (DADissenterGetStatusString(dissenter) as String?) ?? "status 0x\(String(status, radix: 16))"
                    if captured.isEject {
                        captured.continuation.resume(throwing: DriveMonitorError.ejectFailed(detail: message))
                    } else {
                        captured.continuation.resume(throwing: DriveMonitorError.unmountFailed(detail: message))
                    }
                } else {
                    captured.continuation.resume(returning: ())
                }
            }

            if isEject {
                DADiskEject(disk, DADiskEjectOptions(kDADiskEjectOptionDefault), callback, context)
            } else {
                DADiskUnmount(disk, DADiskUnmountOptions(kDADiskUnmountOptionDefault), callback, context)
            }
        }
    }
}
#endif
