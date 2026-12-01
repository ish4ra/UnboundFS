// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation
import UnboundFSCore

/// Parsed and validated NTFS Boot Sector & BIOS Parameter Block (BPB).
public struct NTFSBootSector: Sendable, Equatable {
    public let oemID: String
    public let bytesPerSector: UInt32
    public let sectorsPerCluster: UInt32
    public let clusterSize: UInt32
    public let totalSectors: UInt64
    public let mftClusterNumber: UInt64
    public let mftMirrorClusterNumber: UInt64
    public let mftRecordSize: UInt32
    public let indexBlockSize: UInt32
    public let volumeSerialNumber: UInt64

    public var volumeSerialHex: String {
        let raw = String(volumeSerialNumber, radix: 16, uppercase: true)
        if raw.count >= 16 {
            return raw
        }
        return String(repeating: "0", count: 16 - raw.count) + raw
    }

    public var mftByteOffset: UInt64? {
        let (result, overflow) = mftClusterNumber.multipliedReportingOverflow(by: UInt64(clusterSize))
        return overflow ? nil : result
    }

    public var totalClusters: UInt64 {
        guard sectorsPerCluster > 0 else { return 0 }
        return totalSectors / UInt64(sectorsPerCluster)
    }

    internal enum ParseResult: Equatable {
        case valid(NTFSBootSector)
        case bitLocker(oemID: String)
        case notNTFS(oemID: String)
        case invalid(code: SafetyReasonCode, summary: String, remediation: String)
    }

    private static let ntfsOEMBytes: [UInt8] = Array("NTFS    ".utf8)
    private static let bitLockerOEMBytes: [UInt8] = Array("-FVE-FS-".utf8)

    internal static func parse(bootSector: [UInt8], imageSizeBytes: UInt64) -> ParseResult {
        guard bootSector.count >= 512 else {
            return .invalid(
                code: .truncatedImage,
                summary: "Image is smaller than a 512-byte boot sector (\(bootSector.count) bytes).",
                remediation: "Verify the disk image or partition is complete before attempting access."
            )
        }

        let oemBytes = Array(bootSector[3..<11])
        let oemString = String(bytes: oemBytes, encoding: .ascii) ?? "<non-ascii>"

        if oemBytes == bitLockerOEMBytes {
            return .bitLocker(oemID: oemString)
        }

        if oemBytes != ntfsOEMBytes {
            return .notNTFS(oemID: oemString)
        }

        // Standard BIOS boot sector trailer (0x55 0xAA).
        if bootSector[510] != 0x55 || bootSector[511] != 0xAA {
            return .invalid(
                code: .invalidBootSector,
                summary: "NTFS boot sector is missing the 0x55AA signature.",
                remediation: "Run read-only diagnostics or chkdsk on Windows; do not mount read/write."
            )
        }

        guard let bytesPerSectorRaw = BinaryReader.uint16LE(bootSector, at: 0x0B) else {
            return .invalid(
                code: .invalidBootSector,
                summary: "Unable to read bytes-per-sector field from NTFS BPB.",
                remediation: "Inspect the partition table and boot sector on Windows."
            )
        }

        let bytesPerSector = UInt32(bytesPerSectorRaw)
        guard isPowerOfTwo(bytesPerSector), bytesPerSector >= 512, bytesPerSector <= 4096 else {
            return .invalid(
                code: .invalidBootSector,
                summary: "Invalid NTFS sector size (\(bytesPerSector) bytes).",
                remediation: "Only power-of-two sector sizes from 512 to 4096 bytes are valid NTFS volumes."
            )
        }

        let rawSPC = bootSector[0x0D]
        guard let sectorsPerCluster = decodeSectorsPerCluster(rawSPC) else {
            return .invalid(
                code: .invalidBootSector,
                summary: "Invalid NTFS sectors-per-cluster value (0x\(String(rawSPC, radix: 16, uppercase: true))).",
                remediation: "Boot sector BPB appears corrupted; verify the volume on Windows."
            )
        }

        let (clusterSize, clusterOverflow) = bytesPerSector.multipliedReportingOverflow(by: sectorsPerCluster)
        guard !clusterOverflow, clusterSize >= 512, clusterSize <= 2_097_152 else {
            return .invalid(
                code: .invalidBootSector,
                summary: "Invalid or unsupported NTFS cluster size.",
                remediation: "Verify the volume format; cluster sizes must be between 512 B and 2 MiB."
            )
        }

        guard let totalSectors = BinaryReader.uint64LE(bootSector, at: 0x28),
              let mftCluster = BinaryReader.uint64LE(bootSector, at: 0x30),
              let mftMirrorCluster = BinaryReader.uint64LE(bootSector, at: 0x38),
              let rawClustersPerMFT = BinaryReader.int8(bootSector, at: 0x40),
              let rawClustersPerIndex = BinaryReader.int8(bootSector, at: 0x44),
              let serial = BinaryReader.uint64LE(bootSector, at: 0x48) else {
            return .invalid(
                code: .invalidBootSector,
                summary: "NTFS BPB fields could not be decoded.",
                remediation: "Verify the volume boot sector on Windows."
            )
        }

        guard totalSectors > 0 else {
            return .invalid(
                code: .invalidBootSector,
                summary: "NTFS boot sector declares zero total sectors.",
                remediation: "Boot sector is corrupted; do not mount read/write."
            )
        }

        let (declaredBytes, totalBytesOverflow) = totalSectors.multipliedReportingOverflow(by: UInt64(bytesPerSector))
        guard !totalBytesOverflow else {
            return .invalid(
                code: .outOfBoundsMetadata,
                summary: "NTFS declared volume size overflows 64-bit byte range.",
                remediation: "Image header appears corrupted or malformed."
            )
        }

        if declaredBytes > imageSizeBytes {
            return .invalid(
                code: .truncatedImage,
                summary: "NTFS boot sector declares \(declaredBytes) bytes, but image is only \(imageSizeBytes) bytes.",
                remediation: "Ensure the full partition image is present; truncated volumes cannot be mounted safely."
            )
        }

        guard let mftRecordSize = decodeRecordSize(rawValue: rawClustersPerMFT, clusterSize: clusterSize),
              mftRecordSize >= 512, mftRecordSize <= 65536 else {
            return .invalid(
                code: .invalidBootSector,
                summary: "Invalid MFT record size encoding (\(rawClustersPerMFT)).",
                remediation: "Boot sector appears corrupted; verify the volume on Windows."
            )
        }

        guard let indexBlockSize = decodeRecordSize(rawValue: rawClustersPerIndex, clusterSize: clusterSize),
              indexBlockSize >= 512, indexBlockSize <= 65536 else {
            return .invalid(
                code: .invalidBootSector,
                summary: "Invalid NTFS index block size encoding (\(rawClustersPerIndex)).",
                remediation: "Boot sector appears corrupted; verify the volume on Windows."
            )
        }

        let totalClusters = totalSectors / UInt64(sectorsPerCluster)
        let (mftOffset, mftOffsetOverflow) = mftCluster.multipliedReportingOverflow(by: UInt64(clusterSize))
        let (mftFirstRecordEnd, mftEndOverflow) = mftOffset.addingReportingOverflow(UInt64(mftRecordSize))

        guard !mftOffsetOverflow,
              !mftEndOverflow,
              mftCluster > 0,
              mftCluster < totalClusters,
              mftFirstRecordEnd <= imageSizeBytes else {
            return .invalid(
                code: .outOfBoundsMetadata,
                summary: "NTFS $MFT starting cluster (\(mftCluster)) points outside the volume bounds.",
                remediation: "Volume metadata is out of bounds or truncated; refuse mount."
            )
        }

        let parsed = NTFSBootSector(
            oemID: oemString,
            bytesPerSector: bytesPerSector,
            sectorsPerCluster: sectorsPerCluster,
            clusterSize: clusterSize,
            totalSectors: totalSectors,
            mftClusterNumber: mftCluster,
            mftMirrorClusterNumber: mftMirrorCluster,
            mftRecordSize: mftRecordSize,
            indexBlockSize: indexBlockSize,
            volumeSerialNumber: serial
        )

        return .valid(parsed)
    }

    private static func isPowerOfTwo(_ value: UInt32) -> Bool {
        value > 0 && (value & (value - 1)) == 0
    }

    private static func decodeSectorsPerCluster(_ raw: UInt8) -> UInt32? {
        if raw == 0 {
            return nil
        }
        if raw <= 0x80 {
            let value = UInt32(raw)
            return isPowerOfTwo(value) ? value : nil
        }
        // NTFS extended cluster encoding (0xF4..0xFF -> 2^(-signed))
        let signed = Int8(bitPattern: raw)
        guard signed <= -1, signed >= -12 else {
            return nil
        }
        let shift = UInt32(-Int(signed))
        return UInt32(1) << shift
    }

    private static func decodeRecordSize(rawValue: Int8, clusterSize: UInt32) -> UInt32? {
        if rawValue > 0 {
            let (size, overflow) = UInt32(rawValue).multipliedReportingOverflow(by: clusterSize)
            guard !overflow, isPowerOfTwo(size) else { return nil }
            return size
        } else if rawValue < 0 {
            let shift = -Int(rawValue)
            guard shift >= 9, shift <= 16 else { return nil }
            return UInt32(1) << UInt32(shift)
        } else {
            return nil
        }
    }
}
