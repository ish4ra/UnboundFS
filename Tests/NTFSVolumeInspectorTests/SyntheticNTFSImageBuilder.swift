// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation

/// Pure-Swift FIPS 180-4 SHA-256 implementation for cross-platform (Linux + macOS)
/// test immutability verification without requiring Apple CryptoKit.
enum TestSHA256 {
    private static let k: [UInt32] = [
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
        0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
        0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
        0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
        0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
        0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
        0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
        0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2
    ]

    static func hexDigest(of data: Data) -> String {
        var bytes = [UInt8](data)
        let bitLength = UInt64(bytes.count) &* 8
        bytes.append(0x80)
        while (bytes.count % 64) != 56 {
            bytes.append(0x00)
        }
        for shift in stride(from: 56, through: 0, by: -8) {
            bytes.append(UInt8((bitLength >> UInt64(shift)) & 0xFF))
        }

        var h0: UInt32 = 0x6a09e667
        var h1: UInt32 = 0xbb67ae85
        var h2: UInt32 = 0x3c6ef372
        var h3: UInt32 = 0xa54ff53a
        var h4: UInt32 = 0x510e527f
        var h5: UInt32 = 0x9b05688c
        var h6: UInt32 = 0x1f83d9ab
        var h7: UInt32 = 0x5be0cd19

        var w = [UInt32](repeating: 0, count: 64)

        for chunkStart in stride(from: 0, to: bytes.count, by: 64) {
            for i in 0..<16 {
                let base = chunkStart + i * 4
                w[i] = (UInt32(bytes[base]) << 24)
                    | (UInt32(bytes[base + 1]) << 16)
                    | (UInt32(bytes[base + 2]) << 8)
                    | UInt32(bytes[base + 3])
            }
            for i in 16..<64 {
                let s0 = rotr(w[i - 15], 7) ^ rotr(w[i - 15], 18) ^ (w[i - 15] >> 3)
                let s1 = rotr(w[i - 2], 17) ^ rotr(w[i - 2], 19) ^ (w[i - 2] >> 10)
                w[i] = w[i - 16] &+ s0 &+ w[i - 7] &+ s1
            }

            var a = h0, b = h1, c = h2, d = h3
            var e = h4, f = h5, g = h6, h = h7

            for i in 0..<64 {
                let s1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)
                let ch = (e & f) ^ ((~e) & g)
                let temp1 = h &+ s1 &+ ch &+ k[i] &+ w[i]
                let s0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)
                let maj = (a & b) ^ (a & c) ^ (b & c)
                let temp2 = s0 &+ maj

                h = g
                g = f
                f = e
                e = d &+ temp1
                d = c
                c = b
                b = a
                a = temp1 &+ temp2
            }

            h0 = h0 &+ a
            h1 = h1 &+ b
            h2 = h2 &+ c
            h3 = h3 &+ d
            h4 = h4 &+ e
            h5 = h5 &+ f
            h6 = h6 &+ g
            h7 = h7 &+ h
        }

        return [h0, h1, h2, h3, h4, h5, h6, h7].map { value in
            let hex = String(value, radix: 16, uppercase: false)
            return hex.count < 8 ? String(repeating: "0", count: 8 - hex.count) + hex : hex
        }.joined()
    }

    private static func rotr(_ x: UInt32, _ n: UInt32) -> UInt32 {
        (x >> n) | (x << (32 - n))
    }
}

/// Builds spec-accurate synthetic NTFS raw disk images for deterministic unit testing.
struct SyntheticNTFSImageBuilder {
    enum LogFileFixture {
        case uninitializedFF
        case cleanRSTR
        case uncleanRSTR
        case dualRSTR(page0Clean: Bool, page0LSN: UInt64, page1Clean: Bool, page1LSN: UInt64)
        case versionedRSTR(major: UInt16, minor: UInt16, isClean: Bool)
        case corruptMagic
    }

    enum HiberfilFixture {
        case none
        case resident([UInt8])
        case nonResident([UInt8])
    }

    var oemID: String = "NTFS    "
    var bytesPerSector: UInt16 = 512
    var sectorsPerCluster: UInt8 = 8 // 4096-byte clusters by default
    var totalClusters: UInt64 = 64
    var mftCluster: UInt64 = 4
    var volumeLabel: String = "UNBOUNDFS_TEST"
    var volumeFlags: UInt16 = 0x0000
    var logFile: LogFileFixture = .uninitializedFF
    var hiberfil: HiberfilFixture = .none
    var corruptMFTRecord3Fixup: Bool = false
    var omitBootSignature: Bool = false
    var putRootIndexAllocationInExtensionRecord: Bool = false
    var putLogFileInExtensionRecord: Bool = false
    var cyclicRootAttributeList: Bool = false

    func build() -> Data {
        let clusterSize = Int(bytesPerSector) * Int(sectorsPerCluster)
        let totalBytes = Int(totalClusters) * clusterSize
        var image = [UInt8](repeating: 0, count: totalBytes)

        // 1. Boot sector (offset 0)
        image[0] = 0xEB
        image[1] = 0x52
        image[2] = 0x90
        let oemBytes = Array(oemID.utf8.prefix(8))
        for i in 0..<oemBytes.count {
            image[3 + i] = oemBytes[i]
        }
        writeUInt16LE(&image, at: 0x0B, value: bytesPerSector)
        image[0x0D] = sectorsPerCluster
        let totalSectors = (totalClusters * UInt64(sectorsPerCluster)) - 1
        writeUInt64LE(&image, at: 0x28, value: totalSectors)
        writeUInt64LE(&image, at: 0x30, value: mftCluster)
        writeUInt64LE(&image, at: 0x38, value: mftCluster + 2)
        image[0x40] = UInt8(bitPattern: Int8(-10)) // 2^10 = 1024-byte MFT records
        image[0x44] = UInt8(bitPattern: Int8(-12)) // 2^12 = 4096-byte index blocks
        writeUInt64LE(&image, at: 0x48, value: 0x1122_3344_5566_7788)
        if !omitBootSignature {
            image[510] = 0x55
            image[511] = 0xAA
        }

        // Only populate MFT records if image actually accommodates them.
        let mftOffset = Int(mftCluster) * clusterSize
        let mftRecordSize = 1024
        guard mftOffset + (20 * mftRecordSize) <= totalBytes else {
            return Data(image)
        }

        // Reserve clusters:
        // - MFT: 8 clusters starting at mftCluster (holds up to 32 records at 4 KB cluster or more at 64 KB)
        // - $LogFile data: mftCluster + 8 (2 clusters)
        // - hiberfil.sys non-resident data: logFileLCN + 2 (1 cluster)
        // - root $INDEX_ALLOCATION block: hiberLCN + 2 (1 cluster)
        let logFileLCN: UInt64 = min(mftCluster + 8, totalClusters - 6)
        let hiberLCN: UInt64 = min(logFileLCN + 2, totalClusters - 4)
        let indexAllocLCN: UInt64 = min(hiberLCN + 2, totalClusters - 2)

        // 2. MFT Record 0 ($MFT) with non-resident $DATA runlist covering 8 clusters at mftCluster
        let mftDataAttr = buildNonResidentAttribute(typeCode: 0x80, lcn: mftCluster, clusterCount: 8, realSize: UInt64(8 * clusterSize))
        let record0 = buildMFTRecord(attributes: [mftDataAttr], usn: 0x0001)
        copy(record0, into: &image, at: mftOffset)

        // 3. MFT Record 2 ($LogFile) — optionally placed in extension MFT record 18 via $ATTRIBUTE_LIST (0x20)
        let logPageOffset = Int(logFileLCN) * clusterSize
        let logBytes = buildLogFileBytes(fixture: logFile)
        if logPageOffset + logBytes.count <= totalBytes {
            copy(logBytes, into: &image, at: logPageOffset)
        }
        let logClusters = UInt64(max(1, (logBytes.count + clusterSize - 1) / clusterSize))
        let logDataAttr = buildNonResidentAttribute(typeCode: 0x80, lcn: logFileLCN, clusterCount: logClusters, realSize: UInt64(logBytes.count))
        if putLogFileInExtensionRecord {
            let logExtRecordIndex: UInt64 = 18
            let attrListPayload = buildAttributeListEntry(typeCode: 0x80, recordNumber: logExtRecordIndex)
            let attrListAttr = buildResidentAttribute(typeCode: 0x20, payload: attrListPayload)
            let record2 = buildMFTRecord(attributes: [attrListAttr], usn: 0x0002)
            copy(record2, into: &image, at: mftOffset + 2 * mftRecordSize)

            let record18 = buildMFTRecord(attributes: [logDataAttr], usn: 0x0012)
            copy(record18, into: &image, at: mftOffset + Int(logExtRecordIndex) * mftRecordSize)
        } else {
            let record2 = buildMFTRecord(attributes: [logDataAttr], usn: 0x0002)
            copy(record2, into: &image, at: mftOffset + 2 * mftRecordSize)
        }

        // 4. MFT Record 3 ($Volume)
        var volumeAttrs: [[UInt8]] = []
        if !volumeLabel.isEmpty {
            let labelBytes = encodeUTF16LE(volumeLabel)
            volumeAttrs.append(buildResidentAttribute(typeCode: 0x60, payload: labelBytes))
        }
        var volInfo = [UInt8](repeating: 0, count: 12)
        volInfo[8] = 3 // NTFS 3.1
        volInfo[9] = 1
        writeUInt16LE(&volInfo, at: 10, value: volumeFlags)
        volumeAttrs.append(buildResidentAttribute(typeCode: 0x70, payload: volInfo))
        var record3 = buildMFTRecord(attributes: volumeAttrs, usn: 0x0003)
        if corruptMFTRecord3Fixup {
            // Corrupt sector 0 USN trailer so USA verification detects torn metadata
            record3[510] ^= 0xFF
        }
        copy(record3, into: &image, at: mftOffset + 3 * mftRecordSize)

        // 5. MFT Record 5 (Root directory ".") & optional Record 16 (hiberfil.sys)
        let hiberRecordIndex: UInt64 = 16
        var rootEntries: [(recordNumber: UInt64, fileName: String)] = []
        switch hiberfil {
        case .none:
            break
        case .resident(let content):
            rootEntries.append((hiberRecordIndex, "hiberfil.sys"))
            let dataAttr = buildResidentAttribute(typeCode: 0x80, payload: content)
            let record16 = buildMFTRecord(attributes: [dataAttr], usn: 0x0010)
            copy(record16, into: &image, at: mftOffset + Int(hiberRecordIndex) * mftRecordSize)
        case .nonResident(let content):
            rootEntries.append((hiberRecordIndex, "HIBERFIL.SYS"))
            let hiberOffset = Int(hiberLCN) * clusterSize
            if hiberOffset + content.count <= totalBytes {
                copy(content, into: &image, at: hiberOffset)
            }
            let dataAttr = buildNonResidentAttribute(typeCode: 0x80, lcn: hiberLCN, clusterCount: 1, realSize: UInt64(content.count))
            let record16 = buildMFTRecord(attributes: [dataAttr], usn: 0x0010)
            copy(record16, into: &image, at: mftOffset + Int(hiberRecordIndex) * mftRecordSize)
        }

        if putRootIndexAllocationInExtensionRecord {
            // Base record 5 has an empty $INDEX_ROOT plus $ATTRIBUTE_LIST pointing to record 17 ($INDEX_ALLOCATION).
            let rootExtRecordIndex: UInt64 = 17
            let emptyRootPayload = buildIndexRootPayload(entries: [])
            let indexRootAttr = buildResidentAttribute(typeCode: 0x90, name: "$I30", payload: emptyRootPayload)
            let attrListPayload = buildAttributeListEntry(typeCode: 0xA0, recordNumber: rootExtRecordIndex)
            let attrListAttr = buildResidentAttribute(typeCode: 0x20, payload: attrListPayload)
            let record5 = buildMFTRecord(attributes: [attrListAttr, indexRootAttr], usn: 0x0005)
            copy(record5, into: &image, at: mftOffset + 5 * mftRecordSize)

            let indxBlock = buildIndexAllocationBlock(entries: rootEntries, usn: 0x0055)
            let indxOffset = Int(indexAllocLCN) * clusterSize
            if indxOffset + indxBlock.count <= totalBytes {
                copy(indxBlock, into: &image, at: indxOffset)
            }
            let indexAllocAttr = buildNonResidentAttribute(
                typeCode: 0xA0,
                name: "$I30",
                lcn: indexAllocLCN,
                clusterCount: 1,
                realSize: UInt64(indxBlock.count)
            )
            let record17 = buildMFTRecord(attributes: [indexAllocAttr], usn: 0x0011)
            copy(record17, into: &image, at: mftOffset + Int(rootExtRecordIndex) * mftRecordSize)
        } else if cyclicRootAttributeList {
            // Crafted cyclic $ATTRIBUTE_LIST pointing back to record 5 and to extension record 17 -> record 5.
            let rootExtRecordIndex: UInt64 = 17
            let indexRootPayload = buildIndexRootPayload(entries: rootEntries)
            let indexRootAttr = buildResidentAttribute(typeCode: 0x90, name: "$I30", payload: indexRootPayload)
            let attrListPayload = buildAttributeListEntry(typeCode: 0x90, recordNumber: 5)
                + buildAttributeListEntry(typeCode: 0xA0, recordNumber: rootExtRecordIndex)
            let attrListAttr = buildResidentAttribute(typeCode: 0x20, payload: attrListPayload)
            let record5 = buildMFTRecord(attributes: [attrListAttr, indexRootAttr], usn: 0x0005)
            copy(record5, into: &image, at: mftOffset + 5 * mftRecordSize)

            let backRefPayload = buildAttributeListEntry(typeCode: 0x20, recordNumber: 5)
            let backRefAttr = buildResidentAttribute(typeCode: 0x20, payload: backRefPayload)
            let record17 = buildMFTRecord(attributes: [backRefAttr], usn: 0x0011)
            copy(record17, into: &image, at: mftOffset + Int(rootExtRecordIndex) * mftRecordSize)
        } else {
            let indexRootPayload = buildIndexRootPayload(entries: rootEntries)
            let indexRootAttr = buildResidentAttribute(typeCode: 0x90, name: "$I30", payload: indexRootPayload)
            let record5 = buildMFTRecord(attributes: [indexRootAttr], usn: 0x0005)
            copy(record5, into: &image, at: mftOffset + 5 * mftRecordSize)
        }

        return Data(image)
    }

    // MARK: - Helpers

    private func buildLogFileBytes(fixture: LogFileFixture) -> [UInt8] {
        switch fixture {
        case .uninitializedFF:
            return [UInt8](repeating: 0xFF, count: 4096)
        case .corruptMagic:
            var page = [UInt8](repeating: 0xAA, count: 4096)
            copy(Array("BAD!".utf8), into: &page, at: 0)
            return page
        case .cleanRSTR:
            return buildRSTRPage(isClean: true, currentLSN: 100, usn: 0x0042)
        case .uncleanRSTR:
            return buildRSTRPage(isClean: false, currentLSN: 100, usn: 0x0042)
        case .dualRSTR(let page0Clean, let page0LSN, let page1Clean, let page1LSN):
            return buildRSTRPage(isClean: page0Clean, currentLSN: page0LSN, usn: 0x0041)
                + buildRSTRPage(isClean: page1Clean, currentLSN: page1LSN, usn: 0x0042)
        case .versionedRSTR(let major, let minor, let isClean):
            return buildRSTRPage(isClean: isClean, currentLSN: 900, majorVer: major, minorVer: minor, usn: 0x0042)
        }
    }

    private func buildRSTRPage(
        isClean: Bool,
        currentLSN: UInt64,
        majorVer: UInt16 = 0,
        minorVer: UInt16 = 0,
        usn: UInt16
    ) -> [UInt8] {
        var page = [UInt8](repeating: 0, count: 4096)
        copy(Array("RSTR".utf8), into: &page, at: 0)
        let usaOffset: UInt16 = 0x1E
        let usaCount: UInt16 = 9 // 1 USN + 8 sectors (4096 / 512)
        writeUInt16LE(&page, at: 0x04, value: usaOffset)
        writeUInt16LE(&page, at: 0x06, value: usaCount)
        writeUInt32LE(&page, at: 0x10, value: 4096)
        writeUInt32LE(&page, at: 0x14, value: 4096)
        let restartAreaOffset: UInt16 = 0x30
        writeUInt16LE(&page, at: 0x18, value: restartAreaOffset)
        writeUInt16LE(&page, at: 0x1A, value: minorVer)
        writeUInt16LE(&page, at: 0x1C, value: majorVer)

        let ra = Int(restartAreaOffset)
        writeUInt64LE(&page, at: ra + 0x00, value: currentLSN)
        if isClean {
            writeUInt16LE(&page, at: ra + 0x0C, value: 0xFFFF) // LOGFILE_NO_CLIENT
            writeUInt16LE(&page, at: ra + 0x0E, value: 0x0002) // RESTART_VOLUME_IS_CLEAN
        } else {
            writeUInt16LE(&page, at: ra + 0x0C, value: 0x0000) // Active client 0
            writeUInt16LE(&page, at: ra + 0x0E, value: 0x0000) // Clean flag unset
        }

        encodeUSAFixups(&page, usaOffset: Int(usaOffset), usn: usn)
        return page
    }

    private func buildMFTRecord(attributes: [[UInt8]], usn: UInt16) -> [UInt8] {
        var record = [UInt8](repeating: 0, count: 1024)
        copy(Array("FILE".utf8), into: &record, at: 0)
        let usaOffset = 0x30
        let usaCount: UInt16 = 3 // 1 USN + 2 sectors (1024 / 512)
        writeUInt16LE(&record, at: 0x04, value: UInt16(usaOffset))
        writeUInt16LE(&record, at: 0x06, value: usaCount)
        let firstAttrOffset = 0x38
        writeUInt16LE(&record, at: 0x14, value: UInt16(firstAttrOffset))
        writeUInt16LE(&record, at: 0x16, value: 0x0001) // In use

        var cursor = firstAttrOffset
        for attr in attributes {
            copy(attr, into: &record, at: cursor)
            cursor += attr.count
        }
        writeUInt32LE(&record, at: cursor, value: 0xFFFF_FFFF)
        cursor += 8
        writeUInt32LE(&record, at: 0x18, value: UInt32(cursor))
        writeUInt32LE(&record, at: 0x1C, value: 1024)

        encodeUSAFixups(&record, usaOffset: usaOffset, usn: usn)
        return record
    }

    private func buildResidentAttribute(typeCode: UInt32, name: String = "", payload: [UInt8]) -> [UInt8] {
        let nameBytes = encodeUTF16LE(name)
        let nameOffset = 24
        let valueOffset = align8(nameOffset + nameBytes.count)
        let totalLength = align8(valueOffset + payload.count)

        var attr = [UInt8](repeating: 0, count: totalLength)
        writeUInt32LE(&attr, at: 0, value: typeCode)
        writeUInt32LE(&attr, at: 4, value: UInt32(totalLength))
        attr[8] = 0 // Resident
        attr[9] = UInt8(name.utf16.count)
        writeUInt16LE(&attr, at: 10, value: name.isEmpty ? 0 : UInt16(nameOffset))
        writeUInt32LE(&attr, at: 16, value: UInt32(payload.count))
        writeUInt16LE(&attr, at: 20, value: UInt16(valueOffset))

        if !nameBytes.isEmpty {
            copy(nameBytes, into: &attr, at: nameOffset)
        }
        copy(payload, into: &attr, at: valueOffset)
        return attr
    }

    private func buildNonResidentAttribute(
        typeCode: UInt32,
        name: String = "",
        lcn: UInt64,
        clusterCount: UInt64,
        realSize: UInt64,
        lowestVCN: UInt64 = 0
    ) -> [UInt8] {
        let nameBytes = encodeUTF16LE(name)
        let nameOffset = 64
        let runsOffset = align8(nameOffset + nameBytes.count)
        var runBytes: [UInt8] = []
        // Encode 2-byte length + 2-byte positive LCN delta (header 0x22)
        runBytes.append(0x22)
        runBytes.append(UInt8(clusterCount & 0xFF))
        runBytes.append(UInt8((clusterCount >> 8) & 0xFF))
        runBytes.append(UInt8(lcn & 0xFF))
        runBytes.append(UInt8((lcn >> 8) & 0xFF))
        runBytes.append(0x00) // Terminator

        let totalLength = align8(runsOffset + runBytes.count)
        var attr = [UInt8](repeating: 0, count: totalLength)
        writeUInt32LE(&attr, at: 0, value: typeCode)
        writeUInt32LE(&attr, at: 4, value: UInt32(totalLength))
        attr[8] = 1 // Non-resident
        attr[9] = UInt8(name.utf16.count)
        writeUInt16LE(&attr, at: 10, value: name.isEmpty ? 0 : UInt16(nameOffset))
        writeUInt64LE(&attr, at: 16, value: lowestVCN)
        writeUInt64LE(&attr, at: 24, value: clusterCount > 0 ? lowestVCN + clusterCount - 1 : lowestVCN)
        writeUInt16LE(&attr, at: 32, value: UInt16(runsOffset))
        writeUInt64LE(&attr, at: 40, value: realSize) // allocated size
        writeUInt64LE(&attr, at: 48, value: realSize) // real size
        writeUInt64LE(&attr, at: 56, value: realSize) // initialized size
        if !nameBytes.isEmpty {
            copy(nameBytes, into: &attr, at: nameOffset)
        }
        copy(runBytes, into: &attr, at: runsOffset)
        return attr
    }

    private func buildAttributeListEntry(typeCode: UInt32, recordNumber: UInt64, startingVCN: UInt64 = 0) -> [UInt8] {
        var entry = [UInt8](repeating: 0, count: 32)
        writeUInt32LE(&entry, at: 0, value: typeCode)
        writeUInt16LE(&entry, at: 4, value: 32) // entry length (aligned to 8, >= 26)
        entry[6] = 0 // name length
        entry[7] = 26 // name offset
        writeUInt64LE(&entry, at: 8, value: startingVCN)
        writeUInt64LE(&entry, at: 16, value: recordNumber | (UInt64(1) << 48))
        writeUInt16LE(&entry, at: 24, value: 0) // attribute ID
        return entry
    }

    private func buildIndexEntryBlob(entries: [(recordNumber: UInt64, fileName: String)]) -> [UInt8] {
        var entryBlob: [UInt8] = []
        for entry in entries {
            let nameUTF16 = encodeUTF16LE(entry.fileName)
            let fileNameAttrLen = 66 + nameUTF16.count
            let entryLength = align8(16 + fileNameAttrLen)
            var buf = [UInt8](repeating: 0, count: entryLength)
            writeUInt64LE(&buf, at: 0, value: entry.recordNumber | (UInt64(1) << 48))
            writeUInt16LE(&buf, at: 8, value: UInt16(entryLength))
            writeUInt16LE(&buf, at: 10, value: UInt16(fileNameAttrLen))
            writeUInt32LE(&buf, at: 12, value: 0) // normal entry
            // $FILE_NAME at +16
            writeUInt64LE(&buf, at: 16, value: 5) // parent ref = root
            buf[16 + 64] = UInt8(entry.fileName.utf16.count)
            buf[16 + 65] = 1 // Win32 namespace
            copy(nameUTF16, into: &buf, at: 16 + 66)
            entryBlob.append(contentsOf: buf)
        }

        // Terminal last entry (flags = 0x02)
        var lastEntry = [UInt8](repeating: 0, count: 16)
        writeUInt16LE(&lastEntry, at: 8, value: 16)
        writeUInt32LE(&lastEntry, at: 12, value: 0x02)
        entryBlob.append(contentsOf: lastEntry)
        return entryBlob
    }

    private func buildIndexRootPayload(entries: [(recordNumber: UInt64, fileName: String)]) -> [UInt8] {
        let entryBlob = buildIndexEntryBlob(entries: entries)
        var payload = [UInt8](repeating: 0, count: 32 + entryBlob.count)
        // INDEX_ROOT header (0..15)
        writeUInt32LE(&payload, at: 0, value: 0x30) // $FILE_NAME
        writeUInt32LE(&payload, at: 4, value: 1) // Collation: filename
        writeUInt32LE(&payload, at: 8, value: 4096) // Index block size
        payload[12] = 1
        // INDEX_HEADER (16..31)
        writeUInt32LE(&payload, at: 16, value: 16) // entriesOffset relative to 16
        writeUInt32LE(&payload, at: 20, value: UInt32(16 + entryBlob.count))
        writeUInt32LE(&payload, at: 24, value: UInt32(16 + entryBlob.count))
        copy(entryBlob, into: &payload, at: 32)
        return payload
    }

    private func buildIndexAllocationBlock(entries: [(recordNumber: UInt64, fileName: String)], usn: UInt16) -> [UInt8] {
        var block = [UInt8](repeating: 0, count: 4096)
        copy(Array("INDX".utf8), into: &block, at: 0)
        let usaOffset = 0x28
        let usaCount: UInt16 = 9 // 1 USN + 8 sectors (4096 / 512)
        writeUInt16LE(&block, at: 0x04, value: UInt16(usaOffset))
        writeUInt16LE(&block, at: 0x06, value: usaCount)

        let entryBlob = buildIndexEntryBlob(entries: entries)
        // Index Node Header starts at 0x18 (24); entries start at 0x40 (64 = 24 + 40), cleanly after USA fixup array.
        writeUInt32LE(&block, at: 24, value: 40)
        writeUInt32LE(&block, at: 28, value: UInt32(40 + entryBlob.count))
        writeUInt32LE(&block, at: 32, value: UInt32(4096 - 24))
        copy(entryBlob, into: &block, at: 64)

        encodeUSAFixups(&block, usaOffset: usaOffset, usn: usn)
        return block
    }

    private func encodeUSAFixups(_ buffer: inout [UInt8], usaOffset: Int, usn: UInt16) {
        let sectorCount = buffer.count / 512
        writeUInt16LE(&buffer, at: usaOffset, value: usn)
        for s in 0..<sectorCount {
            let sectorEnd = (s + 1) * 512
            let fixupPos = usaOffset + (s + 1) * 2
            buffer[fixupPos] = buffer[sectorEnd - 2]
            buffer[fixupPos + 1] = buffer[sectorEnd - 1]
            writeUInt16LE(&buffer, at: sectorEnd - 2, value: usn)
        }
    }

    private func encodeUTF16LE(_ string: String) -> [UInt8] {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(string.utf16.count * 2)
        for unit in string.utf16 {
            bytes.append(UInt8(unit & 0xFF))
            bytes.append(UInt8((unit >> 8) & 0xFF))
        }
        return bytes
    }

    private func align8(_ value: Int) -> Int {
        (value + 7) & ~7
    }

    private func copy(_ src: [UInt8], into dst: inout [UInt8], at offset: Int) {
        dst.replaceSubrange(offset..<(offset + src.count), with: src)
    }

    private func writeUInt16LE(_ buf: inout [UInt8], at offset: Int, value: UInt16) {
        buf[offset] = UInt8(value & 0xFF)
        buf[offset + 1] = UInt8((value >> 8) & 0xFF)
    }

    private func writeUInt32LE(_ buf: inout [UInt8], at offset: Int, value: UInt32) {
        buf[offset] = UInt8(value & 0xFF)
        buf[offset + 1] = UInt8((value >> 8) & 0xFF)
        buf[offset + 2] = UInt8((value >> 16) & 0xFF)
        buf[offset + 3] = UInt8((value >> 24) & 0xFF)
    }

    private func writeUInt64LE(_ buf: inout [UInt8], at offset: Int, value: UInt64) {
        for i in 0..<8 {
            buf[offset + i] = UInt8((value >> UInt64(i * 8)) & 0xFF)
        }
    }
}
