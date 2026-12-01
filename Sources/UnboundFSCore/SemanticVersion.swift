// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation

/// Semantic Version (`MAJOR.MINOR.PATCH[-PRERELEASE]`) with SemVer 2.0.0 ordering.
public struct SemanticVersion: Codable, Sendable, Equatable, Comparable, CustomStringConvertible {
    public let major: Int
    public let minor: Int
    public let patch: Int
    public let prerelease: [String]

    public var isPrerelease: Bool {
        !prerelease.isEmpty
    }

    public var description: String {
        let base = "\(major).\(minor).\(patch)"
        if prerelease.isEmpty {
            return base
        }
        return "\(base)-\(prerelease.joined(separator: "."))"
    }

    public init(major: Int, minor: Int, patch: Int, prerelease: [String] = []) {
        self.major = major
        self.minor = minor
        self.patch = patch
        self.prerelease = prerelease
    }

    /// Parses strings like `"v0.1.0-alpha.1"`, `"0.1.0"`, or `"1.2.3-beta.2+build"`.
    public init?(parsing raw: String) {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("v") || trimmed.hasPrefix("V") {
            trimmed.removeFirst()
        }
        // Strip optional build metadata (+...)
        if let plusIdx = trimmed.firstIndex(of: "+") {
            trimmed = String(trimmed[..<plusIdx])
        }

        let mainAndPre = trimmed.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        let numericParts = mainAndPre[0].split(separator: ".", omittingEmptySubsequences: false)
        guard numericParts.count == 3,
              let maj = Int(numericParts[0]), maj >= 0,
              let min = Int(numericParts[1]), min >= 0,
              let pat = Int(numericParts[2]), pat >= 0 else {
            return nil
        }

        var pre: [String] = []
        if mainAndPre.count == 2 {
            let preParts = mainAndPre[1].split(separator: ".", omittingEmptySubsequences: false)
            guard !preParts.isEmpty, preParts.allSatisfy({ !$0.isEmpty }) else {
                return nil
            }
            pre = preParts.map(String.init)
        }

        self.major = maj
        self.minor = min
        self.patch = pat
        self.prerelease = pre
    }

    public static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        if lhs.patch != rhs.patch { return lhs.patch < rhs.patch }

        // A normal release has higher precedence than a prerelease of the same version.
        if lhs.prerelease.isEmpty && rhs.prerelease.isEmpty { return false }
        if lhs.prerelease.isEmpty { return false }
        if rhs.prerelease.isEmpty { return true }

        let count = min(lhs.prerelease.count, rhs.prerelease.count)
        for index in 0..<count {
            let a = lhs.prerelease[index]
            let b = rhs.prerelease[index]
            if a == b { continue }
            if let ai = Int(a), let bi = Int(b) {
                return ai < bi
            }
            // Numeric identifiers always have lower precedence than non-numeric identifiers.
            if Int(a) != nil { return true }
            if Int(b) != nil { return false }
            return a < b
        }

        return lhs.prerelease.count < rhs.prerelease.count
    }
}

/// Cross-platform streaming FIPS 180-4 SHA-256 hasher (zero external dependencies;
/// works identically on Linux and macOS for DMG checksum verification).
public struct PureSHA256: Sendable {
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

    private var h0: UInt32 = 0x6a09e667
    private var h1: UInt32 = 0xbb67ae85
    private var h2: UInt32 = 0x3c6ef372
    private var h3: UInt32 = 0xa54ff53a
    private var h4: UInt32 = 0x510e527f
    private var h5: UInt32 = 0x9b05688c
    private var h6: UInt32 = 0x1f83d9ab
    private var h7: UInt32 = 0x5be0cd19

    private var buffer: [UInt8] = []
    private var totalBytes: UInt64 = 0

    public init() {
        buffer.reserveCapacity(64)
    }

    public mutating func update(_ data: Data) {
        totalBytes &+= UInt64(data.count)
        data.withUnsafeBytes { raw in
            guard let ptr = raw.bindMemory(to: UInt8.self).baseAddress else { return }
            var offset = 0
            let count = data.count

            if !buffer.isEmpty {
                let needed = 64 - buffer.count
                let take = min(needed, count)
                buffer.append(contentsOf: UnsafeBufferPointer(start: ptr, count: take))
                offset += take
                if buffer.count == 64 {
                    processBlock(buffer, offset: 0)
                    buffer.removeAll(keepingCapacity: true)
                }
            }

            while offset + 64 <= count {
                processPointerBlock(ptr.advanced(by: offset))
                offset += 64
            }

            if offset < count {
                buffer.append(contentsOf: UnsafeBufferPointer(start: ptr.advanced(by: offset), count: count - offset))
            }
        }
    }

    public mutating func finalizeHex() -> String {
        let bitLength = totalBytes &* 8
        buffer.append(0x80)
        while (buffer.count % 64) != 56 {
            buffer.append(0x00)
        }
        for shift in stride(from: 56, through: 0, by: -8) {
            buffer.append(UInt8((bitLength >> UInt64(shift)) & 0xFF))
        }
        for blockStart in stride(from: 0, to: buffer.count, by: 64) {
            processBlock(buffer, offset: blockStart)
        }
        buffer.removeAll()

        return [h0, h1, h2, h3, h4, h5, h6, h7].map { value in
            let hex = String(value, radix: 16, uppercase: false)
            return hex.count < 8 ? String(repeating: "0", count: 8 - hex.count) + hex : hex
        }.joined()
    }

    public static func hexDigest(of data: Data) -> String {
        var hasher = PureSHA256()
        hasher.update(data)
        return hasher.finalizeHex()
    }

    public static func hexDigest(ofFileAt path: String, chunkSize: Int = 1_048_576) throws -> String {
        let handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
        defer { try? handle.close() }

        var hasher = PureSHA256()
        while true {
            let chunk = handle.readData(ofLength: chunkSize)
            if chunk.isEmpty {
                break
            }
            hasher.update(chunk)
        }
        return hasher.finalizeHex()
    }

    private mutating func processBlock(_ bytes: [UInt8], offset: Int) {
        bytes.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            processPointerBlock(base.advanced(by: offset))
        }
    }

    private mutating func processPointerBlock(_ ptr: UnsafePointer<UInt8>) {
        var w = [UInt32](repeating: 0, count: 64)
        for i in 0..<16 {
            let b = i * 4
            w[i] = (UInt32(ptr[b]) << 24)
                | (UInt32(ptr[b + 1]) << 16)
                | (UInt32(ptr[b + 2]) << 8)
                | UInt32(ptr[b + 3])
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
            let temp1 = h &+ s1 &+ ch &+ Self.k[i] &+ w[i]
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

    @inline(__always)
    private func rotr(_ x: UInt32, _ n: UInt32) -> UInt32 {
        (x >> n) | (x << (32 - n))
    }
}
