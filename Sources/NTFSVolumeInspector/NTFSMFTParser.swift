// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation
import UnboundFSCore

/// Decoded extent from a non-resident NTFS attribute's data runlist.
internal struct NTFSDataRun: Equatable {
    /// Logical Cluster Number on disk, or `nil` for a sparse (zero-filled) run.
    let lcn: UInt64?
    /// Length of the run in clusters.
    let clusterCount: UInt64
}

/// Decoded NTFS attribute header and payload reference within an MFT record.
internal struct NTFSAttribute {
    let typeCode: UInt32
    let name: String
    let isNonResident: Bool
    let residentData: [UInt8]?
    let dataRuns: [NTFSDataRun]
    let lowestVCN: UInt64
    let realSize: UInt64
}

/// Decoded `$Volume` (MFT record 3) inspection result.
internal struct NTFSVolumeRecordInfo {
    let volumeLabel: String?
    let ntfsVersion: String?
    let volumeFlags: UInt16?
    let isDirty: Bool
    let requiresLogResize: Bool
    let upgradePending: Bool
    let isCorrupted: Bool
}

/// Bounds-checked parser for NTFS MFT records, `$ATTRIBUTE_LIST` extension records,
/// data runs, `$Volume`, `$LogFile`, and root directory `hiberfil.sys`.
internal struct NTFSMFTParser {
    // Well-known MFT record numbers
    static let mftRecordNumber: UInt64 = 0
    static let logFileRecordNumber: UInt64 = 2
    static let volumeRecordNumber: UInt64 = 3
    static let rootDirectoryRecordNumber: UInt64 = 5

    // Well-known NTFS attribute type codes
    static let attrAttributeList: UInt32 = 0x20
    static let attrVolumeName: UInt32 = 0x60
    static let attrVolumeInformation: UInt32 = 0x70
    static let attrData: UInt32 = 0x80
    static let attrIndexRoot: UInt32 = 0x90
    static let attrIndexAllocation: UInt32 = 0xA0
    static let attrEndMarker: UInt32 = 0xFFFF_FFFF

    // $VOLUME_INFORMATION flags
    static let volumeFlagDirty: UInt16 = 0x0001
    static let volumeFlagResizeLogFile: UInt16 = 0x0002
    static let volumeFlagUpgradeOnMount: UInt16 = 0x0004

    // Safety limits against crafted/malicious volumes
    private static let maxAttributesPerRecord = 256
    private static let maxAttributeListBytes = 262_144
    private static let maxAttributeListEntries = 2048
    private static let maxExtensionRecords = 64
    private static let maxDataRuns = 4096
    private static let maxIndexAllocationBlocks = 2048
    private static let maxIndexEntriesPerNode = 16384

    private static let fileMagic: [UInt8] = Array("FILE".utf8)
    private static let indxMagic: [UInt8] = Array("INDX".utf8)
    private static let rstrMagic: [UInt8] = Array("RSTR".utf8)
    private static let chkdMagic: [UInt8] = Array("CHKD".utf8)

    private static let activeHiberSignatures: [[UInt8]] = [
        Array("hibr".utf8),
        Array("HIBR".utf8),
        Array("wake".utf8),
        Array("WAKE".utf8)
    ]

    private let reader: ReadOnlyImageReader
    private let bootSector: NTFSBootSector
    private let mftDataRuns: [NTFSDataRun]

    internal init(reader: ReadOnlyImageReader, bootSector: NTFSBootSector) {
        self.reader = reader
        self.bootSector = bootSector
        self.mftDataRuns = NTFSMFTParser.loadMFTDataRuns(reader: reader, bootSector: bootSector)
    }

    // MARK: - Reading MFT Records

    /// Reads and validates (including USA fixups) the MFT record at `recordNumber`.
    internal func readMFTRecord(number recordNumber: UInt64) -> [UInt8]? {
        let recordSize = UInt64(bootSector.mftRecordSize)
        let (logicalOffset, overflow) = recordNumber.multipliedReportingOverflow(by: recordSize)
        guard !overflow else { return nil }

        let raw: [UInt8]?
        if !mftDataRuns.isEmpty {
            raw = readFromDataRuns(mftDataRuns, logicalOffset: logicalOffset, length: Int(bootSector.mftRecordSize))
        } else if let mftBase = bootSector.mftByteOffset {
            let (physicalOffset, addOverflow) = mftBase.addingReportingOverflow(logicalOffset)
            if addOverflow {
                raw = nil
            } else {
                raw = try? reader.readBytes(at: physicalOffset, length: Int(bootSector.mftRecordSize))
            }
        } else {
            raw = nil
        }

        guard let rawRecord = raw, rawRecord.count == Int(bootSector.mftRecordSize) else {
            return nil
        }
        guard Array(rawRecord[0..<4]) == Self.fileMagic else {
            return nil
        }

        // Apply USA fixups so sector-boundary bytes are accurately restored.
        return BinaryReader.applyUSAFixups(to: rawRecord, stride: 512)
    }

    // MARK: - $Volume (Record 3)

    internal func inspectVolumeRecord() -> NTFSVolumeRecordInfo {
        guard let attributes = parseAllAttributes(forRecordNumber: Self.volumeRecordNumber) else {
            return NTFSVolumeRecordInfo(
                volumeLabel: nil,
                ntfsVersion: nil,
                volumeFlags: nil,
                isDirty: false,
                requiresLogResize: false,
                upgradePending: false,
                isCorrupted: true
            )
        }

        var label: String?
        var version: String?
        var flags: UInt16?
        var foundVolumeInfo = false

        for attr in attributes {
            if attr.typeCode == Self.attrVolumeName, let data = attr.residentData {
                let codeUnits = data.count / 2
                if let decoded = BinaryReader.decodeUTF16LE(data, at: 0, codeUnitCount: codeUnits) {
                    label = decoded
                }
            } else if attr.typeCode == Self.attrVolumeInformation, let data = attr.residentData, data.count >= 12 {
                let major = data[8]
                let minor = data[9]
                if let rawFlags = BinaryReader.uint16LE(data, at: 10) {
                    version = "\(major).\(minor)"
                    flags = rawFlags
                    foundVolumeInfo = true
                }
            }
        }

        guard foundVolumeInfo, let volumeFlags = flags else {
            return NTFSVolumeRecordInfo(
                volumeLabel: label,
                ntfsVersion: version,
                volumeFlags: flags,
                isDirty: false,
                requiresLogResize: false,
                upgradePending: false,
                isCorrupted: true
            )
        }

        return NTFSVolumeRecordInfo(
            volumeLabel: label,
            ntfsVersion: version,
            volumeFlags: volumeFlags,
            isDirty: (volumeFlags & Self.volumeFlagDirty) != 0,
            requiresLogResize: (volumeFlags & Self.volumeFlagResizeLogFile) != 0,
            upgradePending: (volumeFlags & Self.volumeFlagUpgradeOnMount) != 0,
            isCorrupted: false
        )
    }

    // MARK: - $LogFile (Record 2)

    private struct ParsedRestartPage {
        let magic: String
        let majorVersion: UInt16
        let minorVersion: UInt16
        let lsn: Int64
        let clientInUseList: UInt16
        let restartFlags: UInt16
        let isClean: Bool
        let systemPageSize: Int

        var summaryTag: String {
            let flagsHex = String(format: "0x%04X", restartFlags)
            let clientsHex = String(format: "0x%04X", clientInUseList)
            return "\(magic) v\(majorVersion).\(minorVersion) LSN=\(lsn) clients=\(clientsHex) flags=\(flagsHex)"
        }
    }

    internal struct LogFileInspectionResult {
        let state: JournalState
        let isRecoverableV1: Bool
        let detail: String?
    }

    internal func inspectLogFile() -> JournalState {
        inspectLogFileDetailed().state
    }

    internal func inspectLogFileDetailed() -> LogFileInspectionResult {
        guard let attributes = parseAllAttributes(forRecordNumber: Self.logFileRecordNumber) else {
            return LogFileInspectionResult(state: .unreadable, isRecoverableV1: false, detail: "MFT record 2 unreadable")
        }

        guard let dataAttr = attributes.first(where: { $0.typeCode == Self.attrData && $0.name.isEmpty }) else {
            return LogFileInspectionResult(state: .unreadable, isRecoverableV1: false, detail: "$LogFile $DATA missing")
        }

        guard let headerProbe = readAttributeBytes(from: dataAttr, logicalOffset: 0, length: 512),
              headerProbe.count >= 4 else {
            return LogFileInspectionResult(state: .unreadable, isRecoverableV1: false, detail: "$LogFile offset 0 unreadable")
        }

        // Freshly formatted volumes (e.g., mkntfs) initialize $LogFile to all 0xFF (or 0x00).
        let sampleLen = min(headerProbe.count, 512)
        if headerProbe[0..<sampleLen].allSatisfy({ $0 == 0xFF }) || headerProbe[0..<sampleLen].allSatisfy({ $0 == 0x00 }) {
            return LogFileInspectionResult(state: .uninitialized, isRecoverableV1: false, detail: nil)
        }

        // NTFS $LogFile maintains two alternating restart pages: Page 0 at offset 0 and
        // Page 1 at offset `system_page_size` (typically 4096). Matching upstream ntfs-3g
        // (libntfs-3g/logfile.c), inspect both and evaluate cleanliness on the higher-LSN page.
        let page0 = parseRestartPage(from: dataAttr, at: 0)

        var page1: ParsedRestartPage?
        let candidateOffsets: [UInt64]
        if let p0 = page0 {
            candidateOffsets = [UInt64(p0.systemPageSize)]
        } else {
            candidateOffsets = [512, 1024, 2048, 4096, 8192, 16384, 32768, 65536]
        }

        for offset in candidateOffsets {
            if let parsed = parseRestartPage(from: dataAttr, at: offset) {
                page1 = parsed
                break
            }
        }

        let chosen: ParsedRestartPage
        let detail: String
        switch (page0, page1) {
        case (.some(let p0), .some(let p1)):
            chosen = (p1.lsn > p0.lsn) ? p1 : p0
            detail = "p0=[\(p0.summaryTag)], p1=[\(p1.summaryTag)]"
        case (.some(let p0), .none):
            chosen = p0
            detail = "p0=[\(p0.summaryTag)], p1=none"
        case (.none, .some(let p1)):
            chosen = p1
            detail = "p0=none, p1=[\(p1.summaryTag)]"
        case (.none, .none):
            let magicHex = headerProbe.prefix(4).map { String(format: "%02X", $0) }.joined(separator: " ")
            return LogFileInspectionResult(
                state: .unclean,
                isRecoverableV1: false,
                detail: "no valid RSTR/CHKD page (head=\(magicHex))"
            )
        }

        // Matching upstream ntfs-3g (libntfs-3g/volume.c:718): $LogFile v2.0 indicates
        // Windows cached metadata / Fast Startup and is ALWAYS hard-blocked (non-recoverable).
        if chosen.majorVersion == 2 && chosen.minorVersion == 0 {
            return LogFileInspectionResult(state: .unclean, isRecoverableV1: false, detail: detail)
        }

        if chosen.isClean {
            return LogFileInspectionResult(state: .clean, isRecoverableV1: false, detail: detail)
        }

        // Unclosed RSTR v1.1 (typical of Windows 10/11 USB Quick Removal) can be safely
        // recovered by ntfs-3g ONLY with explicit user opt-in when no other safety gate tripped.
        let recoverableV1 = (chosen.magic == "RSTR" && chosen.majorVersion == 1 && chosen.minorVersion == 1)
        return LogFileInspectionResult(state: .unclean, isRecoverableV1: recoverableV1, detail: detail)
    }

    private func readAttributeBytes(from attr: NTFSAttribute, logicalOffset: UInt64, length: Int) -> [UInt8]? {
        if attr.isNonResident {
            return readFromDataRuns(attr.dataRuns, logicalOffset: logicalOffset, length: length)
        }
        guard let resident = attr.residentData else { return nil }
        let start = Int(logicalOffset)
        guard start >= 0, start < resident.count else { return nil }
        let end = min(resident.count, start + length)
        return Array(resident[start..<end])
    }

    private func parseRestartPage(from dataAttr: NTFSAttribute, at offset: UInt64) -> ParsedRestartPage? {
        guard let header = readAttributeBytes(from: dataAttr, logicalOffset: offset, length: 512),
              header.count >= 512 else {
            return nil
        }

        let magic = Array(header[0..<4])
        let isRSTR = (magic == Self.rstrMagic)
        let isCHKD = (magic == Self.chkdMagic)
        guard isRSTR || isCHKD else {
            return nil
        }

        guard let sysPageRaw = BinaryReader.uint32LE(header, at: 0x10) else {
            return nil
        }
        let sysPageSize = Int(sysPageRaw)
        guard sysPageSize >= 512,
              sysPageSize <= 65536,
              (sysPageSize & (sysPageSize - 1)) == 0 else {
            return nil
        }
        if offset > 0 && offset != UInt64(sysPageSize) {
            return nil
        }

        let rawPage: [UInt8]
        if sysPageSize <= 512 {
            rawPage = header
        } else if let full = readAttributeBytes(from: dataAttr, logicalOffset: offset, length: sysPageSize),
                  full.count == sysPageSize {
            rawPage = full
        } else {
            return nil
        }

        guard let restartAreaOffsetRaw = BinaryReader.uint16LE(rawPage, at: 0x18) else {
            return nil
        }
        let restartAreaOffset = Int(restartAreaOffsetRaw)
        let minorVer = BinaryReader.uint16LE(rawPage, at: 0x1A) ?? 0
        let majorVer = BinaryReader.uint16LE(rawPage, at: 0x1C) ?? 0

        let page: [UInt8]
        if let fixed = BinaryReader.applyUSAFixups(to: rawPage, stride: 512) {
            page = fixed
        } else if isCHKD || (restartAreaOffset >= 0x1E && restartAreaOffset + 16 <= 510) {
            // Matching ntfs-3g (libntfs-3g/logfile.c): if the restart area fits entirely before
            // the first sector's 2-byte USA fixup word (offset 510), its fixed header fields are
            // valid even if trailing sectors lack USN protection.
            page = rawPage
        } else {
            return nil
        }

        if isCHKD {
            let chkdskLSN = Int64(bitPattern: BinaryReader.uint64LE(page, at: 0x08) ?? 0)
            return ParsedRestartPage(
                magic: "CHKD",
                majorVersion: majorVer,
                minorVersion: minorVer,
                lsn: chkdskLSN,
                clientInUseList: 0xFFFF,
                restartFlags: 0x0002,
                isClean: true,
                systemPageSize: sysPageSize
            )
        }

        // Restart area needs at least 16 bytes through flags (offset +0x0E..+0x0F).
        guard restartAreaOffset >= 0x1E, restartAreaOffset + 16 <= page.count else {
            return nil
        }

        guard let currentLSNRaw = BinaryReader.uint64LE(page, at: restartAreaOffset + 0x00),
              let clientInUseList = BinaryReader.uint16LE(page, at: restartAreaOffset + 0x0C),
              let restartFlags = BinaryReader.uint16LE(page, at: restartAreaOffset + 0x0E) else {
            return nil
        }

        // LOGFILE_NO_CLIENT (0xFFFF) or RESTART_VOLUME_IS_CLEAN (0x0002) indicates a clean unmount.
        let noActiveClients = (clientInUseList == 0xFFFF)
        let restartCleanFlag = (restartFlags & 0x0002) != 0
        return ParsedRestartPage(
            magic: "RSTR",
            majorVersion: majorVer,
            minorVersion: minorVer,
            lsn: Int64(bitPattern: currentLSNRaw),
            clientInUseList: clientInUseList,
            restartFlags: restartFlags,
            isClean: (noActiveClients || restartCleanFlag),
            systemPageSize: sysPageSize
        )
    }

    // MARK: - Root Directory (Record 5) & hiberfil.sys

    internal func inspectHibernationState() -> HibernationState {
        guard let rootAttributes = parseAllAttributes(forRecordNumber: Self.rootDirectoryRecordNumber) else {
            return .unreadable
        }

        guard let hiberfilRecordNumber = findRootEntry(namedLowercased: "hiberfil.sys", in: rootAttributes) else {
            return .notPresent
        }

        guard let hiberAttrs = parseAllAttributes(forRecordNumber: hiberfilRecordNumber) else {
            return .unreadable
        }

        guard let dataAttr = hiberAttrs.first(where: { $0.typeCode == Self.attrData && $0.name.isEmpty }) else {
            return .unreadable
        }

        let headerBytes: [UInt8]?
        if dataAttr.isNonResident {
            headerBytes = readFromDataRuns(dataAttr.dataRuns, logicalOffset: 0, length: 4)
        } else if let resident = dataAttr.residentData, resident.count >= 4 {
            headerBytes = Array(resident[0..<4])
        } else if let resident = dataAttr.residentData, resident.isEmpty {
            return .inactive
        } else {
            headerBytes = nil
        }

        guard let signature = headerBytes, signature.count == 4 else {
            return .unreadable
        }

        if Self.activeHiberSignatures.contains(signature) {
            return .active
        }

        if signature == [0, 0, 0, 0] {
            return .inactive
        }

        // Unrecognized non-zero header in hiberfil.sys: fail safe by treating as active/unsafe.
        return .active
    }

    // MARK: - Root Index Traversal ($INDEX_ROOT & $INDEX_ALLOCATION)

    private func findRootEntry(namedLowercased target: String, in rootAttributes: [NTFSAttribute]) -> UInt64? {
        // 1. Search resident $INDEX_ROOT (0x90)
        for attr in rootAttributes where attr.typeCode == Self.attrIndexRoot {
            if !attr.name.isEmpty && attr.name != "$I30" {
                continue
            }
            guard let data = attr.residentData, data.count >= 32 else { continue }
            // Index Root header is 16 bytes; Index Node Header starts at byte 16.
            if let found = searchIndexNode(in: data, nodeHeaderOffset: 16, targetLowercased: target) {
                return found
            }
        }

        // 2. Search non-resident $INDEX_ALLOCATION (0xA0) blocks ("INDX")
        let blockSize = Int(bootSector.indexBlockSize)
        guard blockSize >= 512 else { return nil }

        for attr in rootAttributes where attr.typeCode == Self.attrIndexAllocation && attr.isNonResident {
            if !attr.name.isEmpty && attr.name != "$I30" {
                continue
            }
            let totalBlocks = min(Int(attr.realSize / UInt64(blockSize)), Self.maxIndexAllocationBlocks)
            for blockIndex in 0..<totalBlocks {
                let logicalOffset = UInt64(blockIndex) * UInt64(blockSize)
                guard let rawBlock = readFromDataRuns(attr.dataRuns, logicalOffset: logicalOffset, length: blockSize),
                      rawBlock.count == blockSize,
                      Array(rawBlock[0..<4]) == Self.indxMagic,
                      let fixedBlock = BinaryReader.applyUSAFixups(to: rawBlock, stride: 512) else {
                    continue
                }
                // In an INDX block, the Index Node Header starts at offset 0x18 (24).
                if let found = searchIndexNode(in: fixedBlock, nodeHeaderOffset: 24, targetLowercased: target) {
                    return found
                }
            }
        }

        return nil
    }

    private func searchIndexNode(in buffer: [UInt8], nodeHeaderOffset: Int, targetLowercased: String) -> UInt64? {
        guard nodeHeaderOffset >= 0, nodeHeaderOffset + 16 <= buffer.count else {
            return nil
        }
        guard let entriesRelOffset = BinaryReader.uint32LE(buffer, at: nodeHeaderOffset),
              let totalNodeSize = BinaryReader.uint32LE(buffer, at: nodeHeaderOffset + 4) else {
            return nil
        }

        let startOffset = nodeHeaderOffset + Int(entriesRelOffset)
        let endOffset = min(buffer.count, nodeHeaderOffset + Int(totalNodeSize))
        guard startOffset >= nodeHeaderOffset + 16, startOffset < endOffset else {
            return nil
        }

        var cursor = startOffset
        var entryCount = 0

        while cursor + 16 <= endOffset && entryCount < Self.maxIndexEntriesPerNode {
            entryCount += 1

            guard let fileRef = BinaryReader.uint64LE(buffer, at: cursor),
                  let entryLengthRaw = BinaryReader.uint16LE(buffer, at: cursor + 8),
                  let streamLengthRaw = BinaryReader.uint16LE(buffer, at: cursor + 10),
                  let entryFlags = BinaryReader.uint32LE(buffer, at: cursor + 12) else {
                break
            }

            let entryLength = Int(entryLengthRaw)
            let streamLength = Int(streamLengthRaw)

            // Guard against zero/malformed entry lengths.
            guard entryLength >= 16, cursor + entryLength <= endOffset else {
                break
            }

            // Bit 0x02 marks the terminal (last) index entry in this node.
            if (entryFlags & 0x02) != 0 {
                break
            }

            // $FILE_NAME payload starts at cursor + 16; filename length at +0x40 (64), chars at +0x42 (66).
            if streamLength >= 66 && cursor + 16 + streamLength <= cursor + entryLength {
                let fnStart = cursor + 16
                let nameLength = Int(buffer[fnStart + 64])
                if let fileName = BinaryReader.decodeUTF16LE(buffer, at: fnStart + 66, codeUnitCount: nameLength),
                   fileName.lowercased() == targetLowercased {
                    // Lower 48 bits hold the MFT record index; upper 16 bits hold the sequence number.
                    return fileRef & 0x0000_FFFF_FFFF_FFFF
                }
            }

            cursor += entryLength
        }

        return nil
    }

    // MARK: - Attribute & Data Run Decoding ($ATTRIBUTE_LIST Extension Support)

    private struct AttributeKey: Hashable {
        let typeCode: UInt32
        let name: String
    }

    /// Reads an MFT base record and resolves any `$ATTRIBUTE_LIST` (`0x20`) extension MFT
    /// records (resident or non-resident), merging multi-extent non-resident data runs
    /// ordered by `lowestVCN`. Protected against cycles and oversized crafted lists.
    internal func parseAllAttributes(forRecordNumber baseRecordNumber: UInt64) -> [NTFSAttribute]? {
        guard let baseRecord = readMFTRecord(number: baseRecordNumber) else {
            return nil
        }

        var collected = parseAttributes(in: baseRecord)
        let attrListAttrs = collected.filter { $0.typeCode == Self.attrAttributeList }
        guard !attrListAttrs.isEmpty else {
            return Self.mergeNonResidentExtents(collected)
        }

        var visited: Set<UInt64> = [baseRecordNumber]
        var extensionRecords: [UInt64] = []

        for attrList in attrListAttrs {
            let listLength = Int(min(attrList.realSize, UInt64(Self.maxAttributeListBytes)))
            guard listLength >= 26,
                  let listBytes = readAttributeBytes(from: attrList, logicalOffset: 0, length: listLength) else {
                continue
            }
            let refs = Self.parseAttributeListExtensionRecords(
                from: listBytes,
                excluding: &visited,
                maxAdditionalRecords: Self.maxExtensionRecords - extensionRecords.count
            )
            extensionRecords.append(contentsOf: refs)
            if extensionRecords.count >= Self.maxExtensionRecords {
                break
            }
        }

        for extRecordNum in extensionRecords {
            guard let extRecord = readMFTRecord(number: extRecordNum) else {
                continue
            }
            let extAttrs = parseAttributes(in: extRecord).filter { $0.typeCode != Self.attrAttributeList }
            collected.append(contentsOf: extAttrs)
        }

        return Self.mergeNonResidentExtents(collected)
    }

    /// Decodes distinct extension MFT record numbers from a raw `$ATTRIBUTE_LIST` (`0x20`) stream.
    internal static func parseAttributeListExtensionRecords(
        from listBytes: [UInt8],
        excluding visited: inout Set<UInt64>,
        maxAdditionalRecords: Int
    ) -> [UInt64] {
        guard maxAdditionalRecords > 0 else { return [] }
        var extensionRecords: [UInt64] = []
        var cursor = 0
        var entriesSeen = 0

        while cursor + 26 <= listBytes.count && entriesSeen < Self.maxAttributeListEntries {
            entriesSeen += 1
            guard let entryLengthRaw = BinaryReader.uint16LE(listBytes, at: cursor + 4),
                  let mftRefRaw = BinaryReader.uint64LE(listBytes, at: cursor + 16) else {
                break
            }
            let entryLength = Int(entryLengthRaw)
            guard entryLength >= 26, cursor + entryLength <= listBytes.count else {
                break
            }

            let recordNumber = mftRefRaw & 0x0000_FFFF_FFFF_FFFF
            if !visited.contains(recordNumber) {
                visited.insert(recordNumber)
                extensionRecords.append(recordNumber)
                if extensionRecords.count >= maxAdditionalRecords {
                    break
                }
            }

            cursor += entryLength
        }

        return extensionRecords
    }

    /// Combines multi-extent non-resident attributes sharing `(typeCode, name)` into a single
    /// ordered data-run stream sorted by `lowestVCN`, preserving resident attributes unchanged.
    private static func mergeNonResidentExtents(_ attributes: [NTFSAttribute]) -> [NTFSAttribute] {
        var nonResidentGroups: [AttributeKey: [NTFSAttribute]] = [:]
        var orderedKeys: [AttributeKey] = []
        var residentAttributes: [NTFSAttribute] = []

        for attr in attributes {
            if attr.isNonResident {
                let key = AttributeKey(typeCode: attr.typeCode, name: attr.name)
                if nonResidentGroups[key] == nil {
                    orderedKeys.append(key)
                    nonResidentGroups[key] = [attr]
                } else {
                    nonResidentGroups[key]?.append(attr)
                }
            } else {
                residentAttributes.append(attr)
            }
        }

        var merged: [NTFSAttribute] = residentAttributes
        for key in orderedKeys {
            guard let group = nonResidentGroups[key], !group.isEmpty else { continue }
            if group.count == 1 {
                merged.append(group[0])
                continue
            }
            let sorted = group.sorted { $0.lowestVCN < $1.lowestVCN }
            var combinedRuns: [NTFSDataRun] = []
            for extent in sorted {
                let remaining = max(0, Self.maxDataRuns - combinedRuns.count)
                if remaining == 0 { break }
                combinedRuns.append(contentsOf: extent.dataRuns.prefix(remaining))
            }
            let resolvedRealSize = sorted.first(where: { $0.lowestVCN == 0 })?.realSize
                ?? sorted.map(\.realSize).max()
                ?? 0
            merged.append(NTFSAttribute(
                typeCode: key.typeCode,
                name: key.name,
                isNonResident: true,
                residentData: nil,
                dataRuns: combinedRuns,
                lowestVCN: sorted[0].lowestVCN,
                realSize: resolvedRealSize
            ))
        }

        return merged
    }

    internal func parseAttributes(in record: [UInt8]) -> [NTFSAttribute] {
        guard let firstAttrOffsetRaw = BinaryReader.uint16LE(record, at: 0x14),
              let usedSizeRaw = BinaryReader.uint32LE(record, at: 0x18) else {
            return []
        }

        let limit = min(record.count, Int(usedSizeRaw))
        var cursor = Int(firstAttrOffsetRaw)
        guard cursor >= 24, cursor < limit else {
            return []
        }

        var results: [NTFSAttribute] = []
        var count = 0

        while cursor + 4 <= limit && count < Self.maxAttributesPerRecord {
            count += 1
            guard let typeCode = BinaryReader.uint32LE(record, at: cursor) else { break }
            if typeCode == Self.attrEndMarker {
                break
            }

            guard cursor + 16 <= limit,
                  let attrLengthRaw = BinaryReader.uint32LE(record, at: cursor + 4) else {
                break
            }

            let attrLength = Int(attrLengthRaw)
            guard attrLength >= 16, cursor + attrLength <= limit else {
                break
            }

            let nonResidentFlag = record[cursor + 8]
            let nameLength = Int(record[cursor + 9])
            let nameOffset = Int(BinaryReader.uint16LE(record, at: cursor + 10) ?? 0)

            let attrName: String
            if nameLength > 0 && nameOffset >= 16 && nameOffset + (nameLength * 2) <= attrLength {
                attrName = BinaryReader.decodeUTF16LE(record, at: cursor + nameOffset, codeUnitCount: nameLength) ?? ""
            } else {
                attrName = ""
            }

            if nonResidentFlag == 0 {
                // Resident attribute (header >= 24 bytes)
                if attrLength >= 24,
                   let valueLengthRaw = BinaryReader.uint32LE(record, at: cursor + 16),
                   let valueOffsetRaw = BinaryReader.uint16LE(record, at: cursor + 20) {
                    let valueLength = Int(valueLengthRaw)
                    let valueOffset = Int(valueOffsetRaw)
                    if valueOffset >= 24, valueOffset + valueLength <= attrLength {
                        let start = cursor + valueOffset
                        let payload = Array(record[start..<(start + valueLength)])
                        results.append(NTFSAttribute(
                            typeCode: typeCode,
                            name: attrName,
                            isNonResident: false,
                            residentData: payload,
                            dataRuns: [],
                            lowestVCN: 0,
                            realSize: UInt64(valueLength)
                        ))
                    }
                }
            } else {
                // Non-resident attribute (header >= 64 bytes)
                if attrLength >= 64,
                   let lowestVCN = BinaryReader.uint64LE(record, at: cursor + 16),
                   let runsOffsetRaw = BinaryReader.uint16LE(record, at: cursor + 32),
                   let realSize = BinaryReader.uint64LE(record, at: cursor + 48) {
                    let runsOffset = Int(runsOffsetRaw)
                    if runsOffset >= 64 && runsOffset < attrLength {
                        let runSlice = Array(record[(cursor + runsOffset)..<(cursor + attrLength)])
                        let runs = Self.decodeDataRuns(runSlice, totalClusters: bootSector.totalClusters)
                        results.append(NTFSAttribute(
                            typeCode: typeCode,
                            name: attrName,
                            isNonResident: true,
                            residentData: nil,
                            dataRuns: runs,
                            lowestVCN: lowestVCN,
                            realSize: realSize
                        ))
                    }
                }
            }

            cursor += attrLength
        }

        return results
    }

    internal static func decodeDataRuns(_ bytes: [UInt8], totalClusters: UInt64) -> [NTFSDataRun] {
        var runs: [NTFSDataRun] = []
        var cursor = 0
        var currentLCN: Int64 = 0

        while cursor < bytes.count && runs.count < Self.maxDataRuns {
            let header = bytes[cursor]
            if header == 0x00 {
                break
            }
            cursor += 1

            let lengthFieldSize = Int(header & 0x0F)
            let offsetFieldSize = Int((header >> 4) & 0x0F)

            guard lengthFieldSize >= 1, lengthFieldSize <= 8,
                  offsetFieldSize <= 8,
                  cursor + lengthFieldSize + offsetFieldSize <= bytes.count else {
                break
            }

            var clusterCount: UInt64 = 0
            for i in 0..<lengthFieldSize {
                clusterCount |= UInt64(bytes[cursor + i]) << UInt64(i * 8)
            }
            cursor += lengthFieldSize

            guard clusterCount > 0 else {
                break
            }

            if offsetFieldSize == 0 {
                // Sparse run
                runs.append(NTFSDataRun(lcn: nil, clusterCount: clusterCount))
            } else {
                var rawDelta: UInt64 = 0
                for i in 0..<offsetFieldSize {
                    rawDelta |= UInt64(bytes[cursor + i]) << UInt64(i * 8)
                }
                cursor += offsetFieldSize

                // Sign-extend offsetFieldSize-byte signed integer.
                let signBit: UInt64 = 1 << UInt64(offsetFieldSize * 8 - 1)
                let signedDelta: Int64
                if (rawDelta & signBit) != 0 && offsetFieldSize < 8 {
                    let mask = ~((UInt64(1) << UInt64(offsetFieldSize * 8)) - 1)
                    signedDelta = Int64(bitPattern: rawDelta | mask)
                } else {
                    signedDelta = Int64(bitPattern: rawDelta)
                }

                let (nextLCN, overflow) = currentLCN.addingReportingOverflow(signedDelta)
                guard !overflow, nextLCN >= 0 else {
                    break
                }
                let lcnUInt = UInt64(nextLCN)
                let (runEnd, endOverflow) = lcnUInt.addingReportingOverflow(clusterCount)
                guard !endOverflow, runEnd <= totalClusters else {
                    break
                }

                currentLCN = nextLCN
                runs.append(NTFSDataRun(lcn: lcnUInt, clusterCount: clusterCount))
            }
        }

        return runs
    }

    private func readFromDataRuns(_ runs: [NTFSDataRun], logicalOffset: UInt64, length: Int) -> [UInt8]? {
        guard length >= 0 else { return nil }
        if length == 0 { return [] }

        let clusterSize = UInt64(bootSector.clusterSize)
        var output = [UInt8](repeating: 0, count: length)
        var bytesRemaining = length
        var currentLogical = logicalOffset
        var outputCursor = 0

        var runLogicalStart: UInt64 = 0
        for run in runs {
            let (runByteLength, mulOverflow) = run.clusterCount.multipliedReportingOverflow(by: clusterSize)
            guard !mulOverflow else { return nil }
            let (runLogicalEnd, endOverflow) = runLogicalStart.addingReportingOverflow(runByteLength)
            guard !endOverflow else { return nil }

            if currentLogical >= runLogicalStart && currentLogical < runLogicalEnd {
                let offsetInsideRun = currentLogical - runLogicalStart
                let available = runByteLength - offsetInsideRun
                let chunkSize = Int(min(UInt64(bytesRemaining), available))

                if let lcn = run.lcn {
                    let (diskRunStart, diskOverflow) = lcn.multipliedReportingOverflow(by: clusterSize)
                    guard !diskOverflow else { return nil }
                    let (diskOffset, offsetOverflow) = diskRunStart.addingReportingOverflow(offsetInsideRun)
                    guard !offsetOverflow else { return nil }
                    guard let chunk = try? reader.readBytes(at: diskOffset, length: chunkSize) else {
                        return nil
                    }
                    output.replaceSubrange(outputCursor..<(outputCursor + chunkSize), with: chunk)
                }
                // Sparse runs remain zero-filled in `output`.

                outputCursor += chunkSize
                currentLogical += UInt64(chunkSize)
                bytesRemaining -= chunkSize
                if bytesRemaining == 0 {
                    return output
                }
            }

            runLogicalStart = runLogicalEnd
        }

        return nil
    }

    private static func loadMFTDataRuns(reader: ReadOnlyImageReader, bootSector: NTFSBootSector) -> [NTFSDataRun] {
        guard let mftOffset = bootSector.mftByteOffset,
              let rawMFT0 = try? reader.readBytes(at: mftOffset, length: Int(bootSector.mftRecordSize)),
              Array(rawMFT0[0..<4]) == Self.fileMagic,
              let fixedMFT0 = BinaryReader.applyUSAFixups(to: rawMFT0, stride: 512) else {
            return []
        }

        // Parse MFT record 0's unnamed $DATA attribute directly without recursing.
        guard let firstAttrOffsetRaw = BinaryReader.uint16LE(fixedMFT0, at: 0x14),
              let usedSizeRaw = BinaryReader.uint32LE(fixedMFT0, at: 0x18) else {
            return []
        }

        let limit = min(fixedMFT0.count, Int(usedSizeRaw))
        var cursor = Int(firstAttrOffsetRaw)
        var count = 0

        while cursor + 4 <= limit && count < Self.maxAttributesPerRecord {
            count += 1
            guard let typeCode = BinaryReader.uint32LE(fixedMFT0, at: cursor) else { break }
            if typeCode == Self.attrEndMarker { break }
            guard cursor + 16 <= limit,
                  let attrLengthRaw = BinaryReader.uint32LE(fixedMFT0, at: cursor + 4) else { break }
            let attrLength = Int(attrLengthRaw)
            guard attrLength >= 16, cursor + attrLength <= limit else { break }

            let nonResidentFlag = fixedMFT0[cursor + 8]
            let nameLength = Int(fixedMFT0[cursor + 9])

            if typeCode == Self.attrData && nonResidentFlag != 0 && nameLength == 0 && attrLength >= 64 {
                if let runsOffsetRaw = BinaryReader.uint16LE(fixedMFT0, at: cursor + 32) {
                    let runsOffset = Int(runsOffsetRaw)
                    if runsOffset >= 64 && runsOffset < attrLength {
                        let runBytes = Array(fixedMFT0[(cursor + runsOffset)..<(cursor + attrLength)])
                        return decodeDataRuns(runBytes, totalClusters: bootSector.totalClusters)
                    }
                }
            }

            cursor += attrLength
        }

        return []
    }
}
