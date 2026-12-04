// SPDX-License-Identifier: GPL-2.0-or-later

import XCTest
@testable import UnboundFSCore

final class PersistentSigningParserTests: XCTestCase {
    func testExtractIdentitySHA1FromSecurityOutput() {
        let sample = """
          1) AABBCCDDEEFF00112233445566778899AABBCCDD "Apple Development: Someone" (CSSMERR_TP_CERT_EXPIRED)
          2) 0123456789ABCDEF0123456789ABCDEF01234567 "UnboundFS Local Signing" (CSSMERR_TP_NOT_TRUSTED)
             2 identities found
        """
        XCTAssertEqual(
            PersistentSigningParser.extractIdentitySHA1(from: sample),
            "0123456789abcdef0123456789abcdef01234567"
        )
        XCTAssertNil(
            PersistentSigningParser.extractIdentitySHA1(from: sample, commonName: "Nonexistent Cert")
        )
    }

    func testExtractDesignatedLeafSHA1DistinguishesCertFromAdHocCDHash() {
        let certOutput = """
        Executable=/Applications/UnboundFS.app/Contents/MacOS/UnboundFS
        designated => identifier "io.github.ish4ra.UnboundFS" and certificate leaf = H"0123456789abcdef0123456789abcdef01234567"
        """
        XCTAssertEqual(
            PersistentSigningParser.extractDesignatedLeafSHA1(from: certOutput),
            "0123456789abcdef0123456789abcdef01234567"
        )

        let adHocOutput = """
        Executable=/Applications/UnboundFS.app/Contents/MacOS/UnboundFS
        designated => cdhash H"deadbeefdeadbeefdeadbeefdeadbeefdeadbeef"
        """
        XCTAssertNil(PersistentSigningParser.extractDesignatedLeafSHA1(from: adHocOutput))
    }

    func testExtractOpenSSLSHA1FingerprintAndBuildRequirement() {
        let opensslOut = "SHA1 Fingerprint=01:23:45:67:89:AB:CD:EF:01:23:45:67:89:AB:CD:EF:01:23:45:67\n"
        let sha1 = PersistentSigningParser.extractOpenSSLSHA1Fingerprint(from: opensslOut)
        XCTAssertEqual(sha1, "0123456789abcdef0123456789abcdef01234567")

        let req = PersistentSigningParser.buildDesignatedRequirement(leafSHA1: sha1!)
        XCTAssertEqual(
            req,
            "=designated => identifier \"io.github.ish4ra.UnboundFS\" and certificate leaf = H\"0123456789abcdef0123456789abcdef01234567\""
        )
        XCTAssertNil(PersistentSigningParser.buildDesignatedRequirement(leafSHA1: "not-a-sha1"))
    }
}
