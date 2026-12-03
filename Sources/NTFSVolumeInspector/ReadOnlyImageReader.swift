// SPDX-License-Identifier: GPL-2.0-or-later

import CRawDiskIO
import Foundation

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Strictly read-only (`O_RDONLY`) random-access reader backed by POSIX `pread`.
///
/// Opening with `O_RDONLY` guarantees at the operating-system level that the
/// inspector can never modify any byte of the target file, disk image, or raw
/// character/block device (`/dev/rdisk*` on macOS, `/dev/*` on Linux).
internal final class ReadOnlyImageReader {
    enum ReadError: Error, Equatable {
        case permissionDenied(errno: Int32)
        case deviceBusy(errno: Int32)
        case openFailed(errno: Int32)
        case statFailed(errno: Int32)
        case geometryQueryFailed(errno: Int32)
        case outOfBounds(offset: UInt64, length: Int, fileSize: UInt64)
        case ioError(errno: Int32)
        case shortRead(expected: Int, actual: Int)
    }

    private let fd: Int32
    internal let fileSize: UInt64
    internal let alignmentBlockSize: Int

    internal init(path: String, forcedAlignmentBlockSize: Int? = nil) throws {
        let descriptor = open(path, O_RDONLY)
        guard descriptor >= 0 else {
            let err = errno
            if err == EPERM || err == EACCES {
                throw ReadError.permissionDenied(errno: err)
            }
            if err == EBUSY {
                throw ReadError.deviceBusy(errno: err)
            }
            throw ReadError.openFailed(errno: err)
        }

        var st = stat()
        guard fstat(descriptor, &st) == 0 else {
            let err = errno
            close(descriptor)
            throw ReadError.statFailed(errno: err)
        }

        let fileType = st.st_mode & S_IFMT
        let isRawOrBlockDevice = (fileType == S_IFCHR || fileType == S_IFBLK)

        let resolvedSize: UInt64
        let resolvedAlignment: Int

        if isRawOrBlockDevice {
            var deviceSize: UInt64 = 0
            var blockSize: UInt32 = 0
            let queryResult = unboundfs_query_device_geometry(descriptor, &deviceSize, &blockSize)
            guard queryResult == 0, deviceSize > 0, blockSize > 0 else {
                close(descriptor)
                throw ReadError.geometryQueryFailed(errno: queryResult)
            }
            resolvedSize = deviceSize
            resolvedAlignment = max(1, Int(blockSize))
        } else {
            guard st.st_size >= 0 else {
                close(descriptor)
                throw ReadError.statFailed(errno: EINVAL)
            }
            resolvedSize = UInt64(st.st_size)
            resolvedAlignment = 1
        }

        if let forced = forcedAlignmentBlockSize, forced > 0 {
            self.alignmentBlockSize = forced
        } else {
            self.alignmentBlockSize = resolvedAlignment
        }

        self.fd = descriptor
        self.fileSize = resolvedSize
    }

    deinit {
        close(fd)
    }

    /// Reads exactly `length` bytes starting at `offset` without moving any file pointer.
    ///
    /// For raw character devices (such as `/dev/rdisk*` on macOS) where the kernel requires
    /// sector-aligned offsets and transfer lengths, this automatically widens the `pread`
    /// window to `alignmentBlockSize` boundaries and slices the requested byte range.
    internal func readBytes(at offset: UInt64, length: Int) throws -> [UInt8] {
        guard length >= 0 else {
            throw ReadError.outOfBounds(offset: offset, length: length, fileSize: fileSize)
        }
        if length == 0 {
            return []
        }

        let (endOffset, overflow) = offset.addingReportingOverflow(UInt64(length))
        guard !overflow, endOffset <= fileSize, offset <= UInt64(Int64.max) else {
            throw ReadError.outOfBounds(offset: offset, length: length, fileSize: fileSize)
        }

        guard alignmentBlockSize > 1 else {
            return try preadExact(at: offset, length: length)
        }

        let block = UInt64(alignmentBlockSize)
        let alignedStart = (offset / block) * block
        let headDelta = Int(offset - alignedStart)
        let remainder = endOffset % block

        let alignedEnd: UInt64
        if remainder == 0 {
            alignedEnd = endOffset
        } else {
            let (padded, padOverflow) = endOffset.addingReportingOverflow(block - remainder)
            if !padOverflow && padded <= fileSize {
                alignedEnd = padded
            } else {
                alignedEnd = fileSize
            }
        }

        let alignedLengthU64 = alignedEnd - alignedStart
        guard alignedLengthU64 <= UInt64(Int.max), alignedStart <= UInt64(Int64.max) else {
            throw ReadError.outOfBounds(offset: offset, length: length, fileSize: fileSize)
        }

        let alignedBytes = try preadExact(at: alignedStart, length: Int(alignedLengthU64))
        guard headDelta + length <= alignedBytes.count else {
            throw ReadError.shortRead(expected: length, actual: max(0, alignedBytes.count - headDelta))
        }
        return Array(alignedBytes[headDelta..<(headDelta + length)])
    }

    private func preadExact(at offset: UInt64, length: Int) throws -> [UInt8] {
        var buffer = [UInt8](repeating: 0, count: length)
        var totalRead = 0

        while totalRead < length {
            let remaining = length - totalRead
            let currentOffset = off_t(offset + UInt64(totalRead))
            let bytesRead: Int = buffer.withUnsafeMutableBytes { rawBuffer in
                guard let base = rawBuffer.baseAddress else { return -1 }
                return pread(fd, base.advanced(by: totalRead), remaining, currentOffset)
            }

            if bytesRead < 0 {
                if errno == EINTR {
                    continue
                }
                throw ReadError.ioError(errno: errno)
            }
            if bytesRead == 0 {
                throw ReadError.shortRead(expected: length, actual: totalRead)
            }
            totalRead += bytesRead
        }

        return buffer
    }
}

/// Bounds-checked binary decoding helpers for little-endian NTFS structures.
internal enum BinaryReader {
    internal static func uint16LE(_ bytes: [UInt8], at offset: Int) -> UInt16? {
        guard offset >= 0, offset + 2 <= bytes.count else { return nil }
        return UInt16(bytes[offset])
            | (UInt16(bytes[offset + 1]) << 8)
    }

    internal static func uint32LE(_ bytes: [UInt8], at offset: Int) -> UInt32? {
        guard offset >= 0, offset + 4 <= bytes.count else { return nil }
        return UInt32(bytes[offset])
            | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16)
            | (UInt32(bytes[offset + 3]) << 24)
    }

    internal static func uint64LE(_ bytes: [UInt8], at offset: Int) -> UInt64? {
        guard offset >= 0, offset + 8 <= bytes.count else { return nil }
        var value: UInt64 = 0
        for index in 0..<8 {
            value |= UInt64(bytes[offset + index]) << UInt64(index * 8)
        }
        return value
    }

    internal static func int8(_ bytes: [UInt8], at offset: Int) -> Int8? {
        guard offset >= 0, offset < bytes.count else { return nil }
        return Int8(bitPattern: bytes[offset])
    }

    internal static func decodeUTF16LE(_ bytes: [UInt8], at offset: Int, codeUnitCount: Int) -> String? {
        guard offset >= 0, codeUnitCount >= 0 else { return nil }
        let (byteLength, overflow) = codeUnitCount.multipliedReportingOverflow(by: 2)
        guard !overflow, offset + byteLength <= bytes.count else { return nil }
        var units: [UInt16] = []
        units.reserveCapacity(codeUnitCount)
        for i in 0..<codeUnitCount {
            let base = offset + (i * 2)
            let unit = UInt16(bytes[base]) | (UInt16(bytes[base + 1]) << 8)
            units.append(unit)
        }
        return String(decoding: units, as: UTF16.self)
    }

    /// Applies NTFS Update Sequence Array (USA) fixups to a working copy of a record.
    ///
    /// Returns `nil` if the USA header is out of bounds or if any sector's trailing
    /// 2 bytes fail to match the expected Update Sequence Number (indicating torn or
    /// corrupted metadata).
    internal static func applyUSAFixups(
        to record: [UInt8],
        usaOffsetField: Int = 4,
        usaCountField: Int = 6,
        stride: Int = 512
    ) -> [UInt8]? {
        guard stride >= 2, record.count >= stride, record.count % stride == 0 else {
            return nil
        }
        guard let usaOffsetRaw = uint16LE(record, at: usaOffsetField),
              let usaCountRaw = uint16LE(record, at: usaCountField) else {
            return nil
        }

        let usaOffset = Int(usaOffsetRaw)
        let usaCount = Int(usaCountRaw)

        // Must contain at least the 2-byte USN plus one replacement entry per 512-byte sector.
        let sectorCount = record.count / stride
        guard usaCount >= 1 else {
            return nil
        }
        let expectedEntries = sectorCount + 1
        guard usaCount >= expectedEntries else {
            return nil
        }
        let (usaBytes, overflow) = usaCount.multipliedReportingOverflow(by: 2)
        guard !overflow, usaOffset >= 8, usaOffset + usaBytes <= record.count else {
            return nil
        }

        let usn0 = record[usaOffset]
        let usn1 = record[usaOffset + 1]

        var fixed = record
        for sectorIndex in 0..<sectorCount {
            let sectorEnd = (sectorIndex + 1) * stride
            let fixupEntryOffset = usaOffset + (sectorIndex + 1) * 2

            // Verify USN matches end of sector before restoring original bytes.
            if fixed[sectorEnd - 2] != usn0 || fixed[sectorEnd - 1] != usn1 {
                return nil
            }
            fixed[sectorEnd - 2] = record[fixupEntryOffset]
            fixed[sectorEnd - 1] = record[fixupEntryOffset + 1]
        }

        return fixed
    }
}
