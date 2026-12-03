// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation
import UnboundFSCore

/// Strictly read-only (`O_RDONLY`) pre-mount NTFS safety inspector.
///
/// Enforces UnboundFS's data-integrity policy: every volume is inspected read-only
/// before mounting, and writes are only eligible when all safety gates pass.
public struct NTFSVolumeInspector: VolumeInspecting {
    public init() {}

    public func inspect(imagePath: String) -> VolumeSafetyReport {
        let reader: ReadOnlyImageReader
        do {
            reader = try ReadOnlyImageReader(path: imagePath)
        } catch ReadOnlyImageReader.ReadError.permissionDenied(let err) where imagePath.hasPrefix("/dev/") {
            return VolumeSafetyReport(
                targetPath: imagePath,
                imageSizeBytes: 0,
                filesystem: .unknown,
                verdict: .refused,
                defaultMountPolicy: .default,
                reasons: [
                    SafetyReason(
                        code: .fullDiskAccessRequired,
                        summary: "macOS blocked raw disk access to \(imagePath) (errno \(err)). Full Disk Access is required.",
                        remediation: "Open System Settings → Privacy & Security → Full Disk Access, enable UnboundFS (toggle off and back on after updates), quit and reopen UnboundFS, then try again."
                    )
                ],
                metadata: nil
            )
        } catch ReadOnlyImageReader.ReadError.deviceBusy(let err) {
            return VolumeSafetyReport(
                targetPath: imagePath,
                imageSizeBytes: 0,
                filesystem: .unknown,
                verdict: .refused,
                defaultMountPolicy: .default,
                reasons: [
                    SafetyReason(
                        code: .deviceBusy,
                        summary: "Disk device \(imagePath) is currently busy (errno \(err)).",
                        remediation: "Close any open Finder windows or apps using this drive and try again."
                    )
                ],
                metadata: nil
            )
        } catch {
            return VolumeSafetyReport(
                targetPath: imagePath,
                imageSizeBytes: 0,
                filesystem: .unknown,
                verdict: .refused,
                defaultMountPolicy: .default,
                reasons: [
                    SafetyReason(
                        code: .imageUnreadable,
                        summary: "Could not open target image read-only (\(error)).",
                        remediation: "Verify the file path exists and read permissions are granted."
                    )
                ],
                metadata: nil
            )
        }

        let imageSize = reader.fileSize
        let bootBytes: [UInt8]
        do {
            let readLength = Int(min(imageSize, 512))
            bootBytes = try reader.readBytes(at: 0, length: readLength)
        } catch {
            return VolumeSafetyReport(
                targetPath: imagePath,
                imageSizeBytes: imageSize,
                filesystem: .unknown,
                verdict: .refused,
                defaultMountPolicy: .default,
                reasons: [
                    SafetyReason(
                        code: .imageUnreadable,
                        summary: "Failed to read boot sector from image (\(error)).",
                        remediation: "Check storage media health and permissions."
                    )
                ],
                metadata: nil
            )
        }

        let bootSector: NTFSBootSector
        switch NTFSBootSector.parse(bootSector: bootBytes, imageSizeBytes: imageSize) {
        case .valid(let parsed):
            bootSector = parsed

        case .bitLocker(let oemID):
            return VolumeSafetyReport(
                targetPath: imagePath,
                imageSizeBytes: imageSize,
                filesystem: .bitLocker,
                verdict: .refused,
                defaultMountPolicy: .default,
                reasons: [
                    SafetyReason(
                        code: .bitLockerEncrypted,
                        summary: "Volume has BitLocker OEM signature '\(oemID)'.",
                        remediation: "BitLocker-encrypted volumes cannot be mounted by the NTFS backend. Unlock or decrypt on Windows first."
                    )
                ],
                metadata: nil
            )

        case .notNTFS(let oemID):
            return VolumeSafetyReport(
                targetPath: imagePath,
                imageSizeBytes: imageSize,
                filesystem: .unknown,
                verdict: .refused,
                defaultMountPolicy: .default,
                reasons: [
                    SafetyReason(
                        code: .notNTFSVolume,
                        summary: "Volume OEM signature '\(oemID)' is not NTFS.",
                        remediation: "Ensure the target is a raw NTFS partition image rather than a whole-disk MBR/GPT image or another filesystem."
                    )
                ],
                metadata: nil
            )

        case .invalid(let code, let summary, let remediation):
            return VolumeSafetyReport(
                targetPath: imagePath,
                imageSizeBytes: imageSize,
                filesystem: .ntfs,
                verdict: .refused,
                defaultMountPolicy: .default,
                reasons: [
                    SafetyReason(code: code, summary: summary, remediation: remediation)
                ],
                metadata: nil
            )
        }

        // Boot sector is valid and MFT starting location is within bounds.
        let parser = NTFSMFTParser(reader: reader, bootSector: bootSector)
        var reasons: [SafetyReason] = []

        // 1. Validate $MFT record 0 itself.
        if parser.readMFTRecord(number: NTFSMFTParser.mftRecordNumber) == nil {
            reasons.append(SafetyReason(
                code: .corruptedMetadata,
                summary: "Master File Table ($MFT record 0) could not be validated or failed USA fixup verification.",
                remediation: "Mount read-only and run chkdsk on Windows before enabling write access."
            ))
        }

        // 2. Inspect $Volume (record 3) for dirty flag and metadata integrity.
        let volumeInfo = parser.inspectVolumeRecord()
        if volumeInfo.isCorrupted {
            reasons.append(SafetyReason(
                code: .corruptedMetadata,
                summary: "$Volume metadata (MFT record 3) is unreadable or missing $VOLUME_INFORMATION.",
                remediation: "Mount read-only and verify volume health with chkdsk on Windows."
            ))
        } else {
            if volumeInfo.isDirty {
                reasons.append(SafetyReason(
                    code: .dirtyVolume,
                    summary: "NTFS $Volume dirty flag (0x0001) is set.",
                    remediation: "Connect the drive to Windows and run chkdsk before enabling write access."
                ))
            }
            if volumeInfo.requiresLogResize {
                reasons.append(SafetyReason(
                    code: .uncleanJournal,
                    summary: "NTFS $Volume flags indicate a pending $LogFile resize (0x0002).",
                    remediation: "Boot or connect the drive on Windows so NTFS can complete the journal resize."
                ))
            }
            if volumeInfo.upgradePending {
                reasons.append(SafetyReason(
                    code: .volumeUpgradePending,
                    summary: "NTFS $Volume flags indicate an in-progress volume upgrade (0x0004).",
                    remediation: "Complete the NTFS volume upgrade on Windows before enabling write access."
                ))
            }
        }

        // 3. Inspect $LogFile (record 2) for unclean journal state.
        let logResult = parser.inspectLogFileDetailed()
        let journalState = logResult.state
        switch journalState {
        case .clean, .uninitialized:
            break
        case .unclean:
            let detailSuffix = logResult.detail.map { " (\($0))" } ?? ""
            if logResult.isRecoverableV1 {
                reasons.append(SafetyReason(
                    code: .recoverableJournalV1,
                    summary: "Windows Quick-Removal left an unclosed NTFS v1.1 $LogFile journal\(detailSuffix).",
                    remediation: "Safely eject the drive on Windows, or explicitly confirm journal recovery so ntfs-3g can recover the v1.1 journal before enabling writes."
                ))
            } else {
                reasons.append(SafetyReason(
                    code: .uncleanJournal,
                    summary: "NTFS $LogFile journal contains active or cached Windows restart state\(detailSuffix).",
                    remediation: "UnboundFS never resets Windows Fast Startup / v2.0 cached journals. Fully shut down or run chkdsk on Windows first."
                ))
            }
        case .unreadable:
            let detailSuffix = logResult.detail.map { " (\($0))" } ?? ""
            reasons.append(SafetyReason(
                code: .corruptedMetadata,
                summary: "NTFS $LogFile (MFT record 2) could not be read or validated\(detailSuffix).",
                remediation: "Mount read-only and run chkdsk on Windows before enabling write access."
            ))
        }

        // 4. Inspect root directory (record 5) for active Windows hibernation / Fast Startup.
        let hiberState = parser.inspectHibernationState()
        switch hiberState {
        case .notPresent, .inactive:
            break
        case .active:
            reasons.append(SafetyReason(
                code: .windowsHibernated,
                summary: "Active Windows hibernation or Fast Startup signature detected in hiberfil.sys.",
                remediation: "Fully shut down Windows (disable Fast Startup) before enabling write access. UnboundFS never deletes hiberfil.sys."
            ))
        case .unreadable:
            reasons.append(SafetyReason(
                code: .corruptedMetadata,
                summary: "Root directory or hiberfil.sys could not be safely inspected.",
                remediation: "Mount read-only and run chkdsk on Windows."
            ))
        }

        let metadata = VolumeMetadata(
            oemID: bootSector.oemID,
            volumeLabel: volumeInfo.volumeLabel,
            volumeSerialHex: bootSector.volumeSerialHex,
            bytesPerSector: bootSector.bytesPerSector,
            clusterSize: bootSector.clusterSize,
            mftRecordSize: bootSector.mftRecordSize,
            indexBlockSize: bootSector.indexBlockSize,
            totalSectors: bootSector.totalSectors,
            mftClusterNumber: bootSector.mftClusterNumber,
            ntfsVersion: volumeInfo.ntfsVersion,
            volumeFlags: volumeInfo.volumeFlags,
            hibernationState: hiberState,
            journalState: journalState
        )

        let verdict: SafetyVerdict = reasons.isEmpty ? .eligibleForReadWrite : .forcedReadOnly

        return VolumeSafetyReport(
            targetPath: imagePath,
            imageSizeBytes: imageSize,
            filesystem: .ntfs,
            verdict: verdict,
            defaultMountPolicy: .default,
            reasons: reasons,
            metadata: metadata
        )
    }
}
