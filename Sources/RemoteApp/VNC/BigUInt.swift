//
//  BigUInt.swift
//  Remote Control
//
//  Copyright © 2026 Advandz Technologies, LLC.
//

import Foundation

/// Minimal unsigned big integer used only for the Diffie–Hellman exchange in
/// Apple Remote Desktop (RFB security type 30) authentication.
/// Limbs are little-endian UInt32. Modular exponentiation uses Montgomery
/// multiplication, which requires an odd modulus (DH primes always are).
struct BigUInt: Equatable {
    var limbs: [UInt32]

    init(limbs: [UInt32]) {
        self.limbs = limbs
        normalize()
    }

    init(_ value: UInt64) {
        self.init(limbs: [UInt32(truncatingIfNeeded: value), UInt32(truncatingIfNeeded: value >> 32)])
    }

    /// Big-endian byte initializer.
    init(bytes: [UInt8]) {
        var out = [UInt32](repeating: 0, count: (bytes.count + 3) / 4)
        for (i, byte) in bytes.reversed().enumerated() {
            out[i / 4] |= UInt32(byte) << (UInt32(i % 4) * 8)
        }
        self.init(limbs: out)
    }

    mutating func normalize() {
        while limbs.count > 1, limbs.last == 0 { limbs.removeLast() }
        if limbs.isEmpty { limbs = [0] }
    }

    var isZero: Bool { limbs.count == 1 && limbs[0] == 0 }

    var bitWidth: Int {
        guard let top = limbs.last, !(limbs.count == 1 && top == 0) else { return 0 }
        return (limbs.count - 1) * 32 + (32 - top.leadingZeroBitCount)
    }

    func bit(_ i: Int) -> Bool {
        let limb = i / 32
        guard limb < limbs.count else { return false }
        return (limbs[limb] >> UInt32(i % 32)) & 1 == 1
    }

    /// Big-endian bytes, left padded with zeros to `length` (if given).
    func bytes(paddedTo length: Int? = nil) -> [UInt8] {
        var out: [UInt8] = []
        for limb in limbs.reversed() {
            out.append(UInt8(truncatingIfNeeded: limb >> 24))
            out.append(UInt8(truncatingIfNeeded: limb >> 16))
            out.append(UInt8(truncatingIfNeeded: limb >> 8))
            out.append(UInt8(truncatingIfNeeded: limb))
        }
        while out.count > 1, out.first == 0 { out.removeFirst() }
        if let length {
            if out.count < length { out = [UInt8](repeating: 0, count: length - out.count) + out }
            else if out.count > length { out = Array(out.suffix(length)) }
        }
        return out
    }

    static func compare(_ a: [UInt32], _ b: [UInt32]) -> Int {
        let n = max(a.count, b.count)
        for i in stride(from: n - 1, through: 0, by: -1) {
            let x = i < a.count ? a[i] : 0
            let y = i < b.count ? b[i] : 0
            if x != y { return x < y ? -1 : 1 }
        }
        return 0
    }

    /// a -= b, assuming a >= b, both sized to k limbs.
    static func subtractInPlace(_ a: inout [UInt32], _ b: [UInt32]) {
        var borrow: UInt64 = 0
        for i in 0..<a.count {
            let bi = UInt64(i < b.count ? b[i] : 0)
            let ai = UInt64(a[i])
            let diff = ai &- bi &- borrow
            a[i] = UInt32(truncatingIfNeeded: diff)
            borrow = (ai < bi + borrow) ? 1 : 0
        }
    }

    /// Reduces `self` modulo `m` by shift-and-subtract (fine for the small sizes used here).
    func mod(_ m: BigUInt) -> BigUInt {
        if BigUInt.compare(limbs, m.limbs) < 0 { return self }
        let k = m.limbs.count
        var r = [UInt32](repeating: 0, count: k + 1)
        for i in stride(from: bitWidth - 1, through: 0, by: -1) {
            // r = r * 2 + bit
            var carry: UInt32 = bit(i) ? 1 : 0
            for j in 0..<r.count {
                let next = r[j] >> 31
                r[j] = (r[j] << 1) | carry
                carry = next
            }
            if BigUInt.compare(r, m.limbs) >= 0 { BigUInt.subtractInPlace(&r, m.limbs) }
        }
        return BigUInt(limbs: r)
    }

    /// self^exponent mod modulus. Modulus must be odd.
    func power(_ exponent: BigUInt, modulus n: BigUInt) -> BigUInt {
        precondition(n.limbs[0] & 1 == 1, "Montgomery modulus must be odd")
        let k = n.limbs.count
        let nl = n.limbs

        // n0inv = -n^-1 mod 2^32 (Newton iteration)
        var inv: UInt32 = 1
        for _ in 0..<5 { inv = inv &* (2 &- nl[0] &* inv) }
        let n0inv = 0 &- inv

        func montMul(_ a: [UInt32], _ b: [UInt32]) -> [UInt32] {
            var t = [UInt32](repeating: 0, count: k + 2)
            for i in 0..<k {
                var c: UInt64 = 0
                let bi = UInt64(b[i])
                for j in 0..<k {
                    let s = UInt64(t[j]) + UInt64(a[j]) * bi + c
                    t[j] = UInt32(truncatingIfNeeded: s)
                    c = s >> 32
                }
                var s = UInt64(t[k]) + c
                t[k] = UInt32(truncatingIfNeeded: s)
                t[k + 1] = UInt32(truncatingIfNeeded: s >> 32)

                let m = UInt64(t[0] &* n0inv)
                s = UInt64(t[0]) + m * UInt64(nl[0])
                c = s >> 32
                for j in 1..<k {
                    s = UInt64(t[j]) + m * UInt64(nl[j]) + c
                    t[j - 1] = UInt32(truncatingIfNeeded: s)
                    c = s >> 32
                }
                s = UInt64(t[k]) + c
                t[k - 1] = UInt32(truncatingIfNeeded: s)
                t[k] = t[k + 1] &+ UInt32(truncatingIfNeeded: s >> 32)
                t[k + 1] = 0
            }
            var r = Array(t[0...k])
            if BigUInt.compare(r, nl) >= 0 { BigUInt.subtractInPlace(&r, nl) }
            return Array(r[0..<k])
        }

        func padded(_ x: BigUInt) -> [UInt32] {
            var l = x.limbs
            if l.count < k { l += [UInt32](repeating: 0, count: k - l.count) }
            return Array(l[0..<k])
        }

        // R mod n and R^2 mod n via repeated doubling.
        var r = [UInt32](repeating: 0, count: k + 1)
        r[0] = 1
        func double(_ x: inout [UInt32]) {
            var carry: UInt32 = 0
            for j in 0..<x.count {
                let next = x[j] >> 31
                x[j] = (x[j] << 1) | carry
                carry = next
            }
            if BigUInt.compare(x, nl) >= 0 { BigUInt.subtractInPlace(&x, nl) }
        }
        for _ in 0..<(32 * k) { double(&r) }
        let rModN = Array(r[0..<k])
        for _ in 0..<(32 * k) { double(&r) }
        let r2 = Array(r[0..<k])

        let base = montMul(padded(self.mod(n)), r2)
        var result = rModN
        let bits = exponent.bitWidth
        if bits > 0 {
            for i in stride(from: bits - 1, through: 0, by: -1) {
                result = montMul(result, result)
                if exponent.bit(i) { result = montMul(result, base) }
            }
        }
        var one = [UInt32](repeating: 0, count: k)
        one[0] = 1
        return BigUInt(limbs: montMul(result, one))
    }
}
