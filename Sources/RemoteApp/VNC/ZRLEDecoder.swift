//
//  ZRLEDecoder.swift
//  Remote Control
//
//  Copyright © 2026 Advandz Technologies, LLC.
//

import Foundation
import zlib

/// Failures while decoding ZRLE data.
enum ZRLEError: LocalizedError {
    case inflate(Int32)
    case truncated
    var errorDescription: String? {
        switch self {
        case .inflate(let c): return String(localized: "ZRLE decompression failed (\(Int(c)))")
        case .truncated: return String(localized: "ZRLE data truncated")
        }
    }
}

/// ZRLE decoder (RFC 6143 §7.7.6). The zlib stream persists for the whole connection.
final class ZRLEDecoder {
    private var stream = z_stream()
    private var initialized = false
    /// Reused inflate output buffer.
    private var out = [UInt8]()

    deinit { if initialized { inflateEnd(&stream) } }

    /// Inflates one rectangle's compressed data. The zlib state carries over from the
    /// previous rectangle, as the protocol requires, so a fresh stream is never started.
    private func inflateAll(_ input: [UInt8]) throws -> [UInt8] {
        if !initialized {
            let r = inflateInit_(&stream, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
            guard r == Z_OK else { throw ZRLEError.inflate(r) }
            initialized = true
        }
        var result = [UInt8]()
        result.reserveCapacity(input.count * 4)
        if out.count < 256 * 1024 { out = [UInt8](repeating: 0, count: 256 * 1024) }
        var input = input
        try input.withUnsafeMutableBufferPointer { inBuf in
            stream.next_in = inBuf.baseAddress
            stream.avail_in = uInt(inBuf.count)
            // Keep inflating while input remains or the output buffer filled up completely.
            // Z_BUF_ERROR just means "no progress possible right now", not a failure.
            repeat {
                let produced: Int = try out.withUnsafeMutableBufferPointer { outBuf in
                    stream.next_out = outBuf.baseAddress
                    stream.avail_out = uInt(outBuf.count)
                    let r = inflate(&stream, Z_SYNC_FLUSH)
                    if r != Z_OK && r != Z_STREAM_END && r != Z_BUF_ERROR { throw ZRLEError.inflate(r) }
                    return outBuf.count - Int(stream.avail_out)
                }
                result.append(contentsOf: out[0..<produced])
                if produced == 0 { break }
            } while stream.avail_in > 0 || stream.avail_out == 0
        }
        return result
    }

    /// Reads one ZRLE rectangle (u32 length + zlib data) and draws it into `fb`.
    /// The data is a sequence of 64×64 tiles, each starting with a subencoding byte.
    func decode(socket: BlockingSocket, fb: Framebuffer, x rx: Int, y ry: Int, w rw: Int, h rh: Int) throws {
        let length = Int(try socket.u32())
        let compressed = try socket.readBytes(length)
        let data = try inflateAll(compressed)
        var p = 0

        @inline(__always) func byte() throws -> UInt8 {
            guard p < data.count else { throw ZRLEError.truncated }
            defer { p += 1 }
            return data[p]
        }
        /// CPIXEL: with our 32bpp / depth-24 format ZRLE sends only 3 bytes per pixel (B, G, R).
        @inline(__always) func cpixel() throws -> UInt32 {
            guard p + 3 <= data.count else { throw ZRLEError.truncated }
            let v = UInt32(data[p]) | UInt32(data[p + 1]) << 8 | UInt32(data[p + 2]) << 16 | 0xFF000000
            p += 3
            return v
        }
        /// Run length is 1 + the sum of bytes, continuing while a byte is 255.
        func runLength() throws -> Int {
            var len = 1
            while true {
                let b = try byte()
                len += Int(b)
                if b != 255 { break }
            }
            return len
        }

        var palette = [UInt32](repeating: 0, count: 128)
        var ty = 0
        while ty < rh {
            let th = min(64, rh - ty)
            var tx = 0
            while tx < rw {
                let tw = min(64, rw - tx)
                let ox = rx + tx, oy = ry + ty
                let sub = try byte()
                switch sub {
                case 0: // raw
                    for j in 0..<th { for i in 0..<tw { fb.set(ox + i, oy + j, try cpixel()) } }
                case 1: // solid
                    fb.fill(x: ox, y: oy, w: tw, h: th, color: try cpixel())
                case 2...16: // packed palette
                    // Indices use 1, 2 or 4 bits, most significant first; each row starts on a new byte.
                    let n = Int(sub)
                    for i in 0..<n { palette[i] = try cpixel() }
                    let bits = n == 2 ? 1 : (n <= 4 ? 2 : 4)
                    let mask = (1 << bits) - 1
                    for j in 0..<th {
                        var shift = 8
                        var cur: UInt8 = 0
                        for i in 0..<tw {
                            if shift == 8 { cur = try byte(); shift = 0 }
                            shift += bits
                            let idx = Int(cur >> UInt8(8 - shift)) & mask
                            fb.set(ox + i, oy + j, palette[idx])
                            if shift == 8 { continue }
                        }
                    }
                case 128: // plain RLE: (pixel, run length) pairs
                    var i = 0
                    let total = tw * th
                    while i < total {
                        let c = try cpixel()
                        let len = try runLength()
                        for k in i..<min(total, i + len) { fb.set(ox + k % tw, oy + k / tw, c) }
                        i += len
                    }
                case 130...255: // palette RLE
                    // Palette of (sub - 128) colours, then index bytes; the top bit marks
                    // a run (followed by a run length), otherwise it's a single pixel.
                    let n = Int(sub) - 128
                    for i in 0..<n { palette[i] = try cpixel() }
                    var i = 0
                    let total = tw * th
                    while i < total {
                        let b = try byte()
                        let c = palette[Int(b & 0x7f)]
                        let len = (b & 0x80) != 0 ? try runLength() : 1
                        for k in i..<min(total, i + len) { fb.set(ox + k % tw, oy + k / tw, c) }
                        i += len
                    }
                default:
                    // 17–127 and 129 are undefined subencodings; treat them as corrupt data.
                    throw ZRLEError.truncated
                }
                tx += 64
            }
            ty += 64
        }
    }
}
