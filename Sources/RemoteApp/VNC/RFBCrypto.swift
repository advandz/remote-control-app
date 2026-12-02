//
//  RFBCrypto.swift
//  Remote Control
//
//  Copyright © 2026 Advandz Technologies, LLC.
//

import Foundation
import CommonCrypto
import CryptoKit
import Security

/// A CommonCrypto call failed; carries the CCCryptorStatus.
enum RFBCryptoError: LocalizedError {
    case cryptFailed(Int32)
    var errorDescription: String? {
        switch self {
        case .cryptFailed(let s): return String(localized: "Encryption failed (CommonCrypto status \(Int(s)))")
        }
    }
}

/// Crypto for the RFB security types we support: classic VNC Auth and Apple Remote Desktop.
enum RFBCrypto {
    /// Cryptographically secure random bytes.
    static func randomBytes(_ count: Int) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: count)
        _ = SecRandomCopyBytes(kSecRandomDefault, count, &out)
        return out
    }

    /// Encrypts `data` in ECB mode without padding (inputs are always whole blocks).
    /// ECB is weak, but it is what both protocols specify.
    private static func ecb(_ algorithm: CCAlgorithm, key: [UInt8], data: [UInt8]) throws -> [UInt8] {
        var out = [UInt8](repeating: 0, count: data.count + 32)
        var moved = 0
        let status = CCCrypt(CCOperation(kCCEncrypt), algorithm, CCOptions(kCCOptionECBMode),
                             key, key.count, nil, data, data.count, &out, out.count, &moved)
        guard status == kCCSuccess else { throw RFBCryptoError.cryptFailed(status) }
        return Array(out[0..<moved])
    }

    /// Classic VNC authentication (security type 2): DES-ECB the 16-byte challenge
    /// with the password (max 8 chars) where each key byte has its bits reversed.
    /// The bit reversal is a historical quirk of the original VNC implementation.
    static func vncAuthResponse(challenge: [UInt8], password: String) throws -> [UInt8] {
        var key = [UInt8](repeating: 0, count: 8)
        let pw = Array(password.utf8.prefix(8))
        for (i, b) in pw.enumerated() {
            var r: UInt8 = 0
            for bit in 0..<8 where (b >> bit) & 1 == 1 { r |= 1 << (7 - bit) }
            key[i] = r
        }
        return try ecb(CCAlgorithm(kCCAlgorithmDES), key: key, data: challenge)
    }

    /// Apple Remote Desktop authentication (security type 30).
    /// Returns (128-byte encrypted credentials, our public key padded to keyLength).
    ///
    /// Diffie–Hellman with the server's generator and prime; the shared secret is
    /// hashed with MD5 to form an AES-128 key that encrypts the credential block.
    static func ardAuthResponse(generator: [UInt8], prime: [UInt8], peerPublicKey: [UInt8],
                                username: String, password: String) throws -> (credentials: [UInt8], publicKey: [UInt8]) {
        let keyLength = prime.count
        let p = BigUInt(bytes: prime)
        let g = BigUInt(bytes: generator)
        let peer = BigUInt(bytes: peerPublicKey)

        // Random private exponent below p; zero would give a trivial key.
        var priv = BigUInt(bytes: randomBytes(keyLength))
        priv = priv.mod(p)
        if priv.isZero { priv = BigUInt(2) }

        let pub = g.power(priv, modulus: p).bytes(paddedTo: keyLength)
        let secret = peer.power(priv, modulus: p).bytes(paddedTo: keyLength)
        let aesKey = Array(Insecure.MD5.hash(data: Data(secret)))

        // 128-byte block: user name at 0, password at 64, each NUL-terminated (max 63 bytes).
        // Unused bytes stay random so the padding reveals nothing about the lengths.
        var creds = randomBytes(128)
        func put(_ s: String, at offset: Int) {
            let b = Array(s.utf8.prefix(63))
            for (i, x) in b.enumerated() { creds[offset + i] = x }
            creds[offset + b.count] = 0
        }
        put(username, at: 0)
        put(password, at: 64)
        let encrypted = try ecb(CCAlgorithm(kCCAlgorithmAES), key: aesKey, data: creds)
        return (Array(encrypted.prefix(128)), pub)
    }
}
