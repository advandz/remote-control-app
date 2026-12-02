//
//  CryptoTests.swift
//  Remote Control
//
//  Copyright © 2026 Advandz Technologies, LLC.
//

import XCTest
import CommonCrypto
import CryptoKit
@testable import RemoteApp

/// Checks the VNC/ARD crypto primitives and the scanner's parsing helpers against known values.
final class CryptoTests: XCTestCase {
    /// The 1024-bit MODP prime from RFC 2409 (Oakley group 2), the size ARD servers typically use.
    static let oakley2 = "FFFFFFFFFFFFFFFFC90FDAA22168C234C4C6628B80DC1CD129024E088A67CC74020BBEA63B139B22514A08798E3404DDEF9519B3CD3A431B302B0A6DF25F14374FE1356D6D51C245E485B576625E7EC6F44C42E9A637ED6B0BFF5CB6F406B7EDEE386BFB5A899FA5AE9F24117C4B1FE649286651ECE65381FFFFFFFFFFFFFFFF"

    /// Decodes a hex string to bytes, padding an odd length with a leading zero.
    static func hex(_ s: String) -> [UInt8] {
        var s = s
        if s.count % 2 == 1 { s = "0" + s }
        var out: [UInt8] = []
        var i = s.startIndex
        while i < s.endIndex {
            let j = s.index(i, offsetBy: 2)
            out.append(UInt8(s[i..<j], radix: 16)!)
            i = j
        }
        return out
    }

    /// Expected values were computed with Python's `pow(base, exp, mod)`.
    func testModPowMatchesPython() {
        let p = BigUInt(bytes: Self.hex(Self.oakley2))
        let r1 = BigUInt(2).power(BigUInt(bytes: Self.hex("1234567890abcdef1122334455667788")), modulus: p)
        XCTAssertEqual(r1.bytes(), Self.hex("5d90f425d49c21b36c157ac67f5d4200dc1ec21cc732d6b65fdb64d6eedfc0627b9e8fd4dadb54dff92015c5f0b300c51817cfed5012522aeb90ee966bc1470e14455bcdd115d09ca1e314ded8198b696f42aac7a2c5a6e33d51a2b60fcc98c70c41325671f0344e7208e04463b89315a8b3ac9a0b9e862e3b0d9d5ebf2eb2af"))
        let r2 = BigUInt(bytes: Self.hex("deadbeefcafebabe12345")).power(BigUInt(bytes: Self.hex("fedcba987654321")), modulus: p)
        XCTAssertEqual(r2.bytes(), Self.hex("6373907849df1b8514f764b308103629a59af747887d0b5350ec3a93fc4e3ec750f2980240716231195296694903e5ef1222a2354828dfc70c047da32d08c0df5ea79e1e649b4a957fd14a7a53b8e0c3c9072b1db81f6f542d6b91fbdd5f21b67231cd3970e698298d35675835b598ee3ef2eb25f8900335bd11af2c207f66d2"))
        // Small sanity check: 3^5 mod 7 = 5.
        XCTAssertEqual(BigUInt(3).power(BigUInt(5), modulus: BigUInt(7)), BigUInt(5))
    }

    /// Expected response computed with OpenSSL using VNC's bit-reversed DES key.
    func testVNCAuthDESMatchesOpenSSL() throws {
        let challenge = Array<UInt8>(0..<16)
        let r = try RFBCrypto.vncAuthResponse(challenge: challenge, password: "test1234")
        XCTAssertEqual(r, Self.hex("6cc4e18b1fca177861bba3c68ebc918f"))
    }

    /// Simulates the server side of ARD auth and checks it can decrypt the credentials.
    func testARDAuthRoundTrip() throws {
        let primeBytes = Self.hex(Self.oakley2)
        let p = BigUInt(bytes: primeBytes)
        let serverPriv = BigUInt(bytes: RFBCrypto.randomBytes(32))
        let serverPub = BigUInt(2).power(serverPriv, modulus: p).bytes(paddedTo: 128)
        let resp = try RFBCrypto.ardAuthResponse(generator: [0, 2], prime: primeBytes, peerPublicKey: serverPub,
                                                 username: "alice", password: "s3cret!")
        XCTAssertEqual(resp.credentials.count, 128)
        XCTAssertEqual(resp.publicKey.count, 128)
        // Server side: derive the shared secret, MD5 it into an AES-128 key and decrypt the
        // 128-byte block (64 bytes username, 64 bytes password, NUL-padded).
        let secret = BigUInt(bytes: resp.publicKey).power(serverPriv, modulus: p).bytes(paddedTo: 128)
        let key = Array(Insecure.MD5.hash(data: Data(secret)))
        var out = [UInt8](repeating: 0, count: 160)
        var moved = 0
        let st = CCCrypt(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionECBMode),
                         key, 16, nil, resp.credentials, 128, &out, out.count, &moved)
        XCTAssertEqual(st, CCCryptorStatus(kCCSuccess))
        let user = String(decoding: out[0..<64].prefix { $0 != 0 }, as: UTF8.self)
        let pass = String(decoding: out[64..<128].prefix { $0 != 0 }, as: UTF8.self)
        XCTAssertEqual(user, "alice")
        XCTAssertEqual(pass, "s3cret!")
    }

    func testMACParsingAndRanges() {
        // `arp` drops leading zeros, so unnormalized MACs have too few hex digits to parse.
        XCTAssertEqual(WakeOnLAN.parseMAC("a:b:c:d:e:f"), nil)
        XCTAssertEqual(WakeOnLAN.parseMAC(ARPTable.normalizeMAC("a:b:c:d:e:f")), [0xa, 0xb, 0xc, 0xd, 0xe, 0xf])
        XCTAssertEqual(NetworkScanner.parseRanges("10.0.0.1-10.0.0.3").count, 3)
        XCTAssertEqual(NetworkScanner.parseRanges("192.168.1.0/24").count, 254)
        XCTAssertEqual(
            NetworkScanner.parseRanges("10.0.0.5-7").map(NetworkInterfaceInfo.ipString),
            ["10.0.0.5", "10.0.0.6", "10.0.0.7"]
        )
    }

    func testOSFingerprint() {
        var h = DiscoveredHost(address: "1.2.3.4")
        h.services = [.ssh]; h.sshBanner = "SSH-2.0-OpenSSH_for_Windows_9.5"
        XCTAssertEqual(OSFingerprint.classify(h).0, .windows)
        h.sshBanner = "SSH-2.0-OpenSSH_9.6p1 Ubuntu-3ubuntu13"
        XCTAssertEqual(OSFingerprint.classify(h).0, .linux)
        h.services = [.vnc, .ssh]; h.rfbVersion = "003.889"
        XCTAssertEqual(OSFingerprint.classify(h).0, .macOS)
    }
}
