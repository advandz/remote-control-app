//
//  BlockingSocket.swift
//  Remote Control
//
//  Copyright © 2026 Advandz Technologies, LLC.
//

import Foundation
import Darwin

/// Errors raised by `BlockingSocket`, with user-facing descriptions.
enum SocketError: LocalizedError {
    case resolve(String)
    case connect(String)
    case closed
    case timeout
    case io(String)

    var errorDescription: String? {
        switch self {
        case .resolve(let h): return String(localized: "Could not resolve \(h)")
        case .connect(let m): return String(localized: "Connection failed: \(m)")
        case .closed: return String(localized: "Connection closed by remote host")
        case .timeout: return String(localized: "Connection timed out")
        case .io(let m): return String(localized: "Network error: \(m)")
        }
    }
}

/// A simple blocking TCP socket with a 256 KiB read buffer. Reads happen on the
/// connection's own thread; writes are serialized with a lock so input events
/// from the main thread can be sent while the reader is blocked.
final class BlockingSocket {
    private var fd: Int32 = -1
    private let writeLock = NSLock()
    /// Unread data lives in `buffer[bufStart..<bufEnd]`.
    private var buffer = [UInt8](repeating: 0, count: 256 * 1024)
    private var bufStart = 0
    private var bufEnd = 0

    deinit { close() }

    // MARK: - Connection

    /// Resolves `host` and tries each address in turn until one connects within `timeout`.
    func connect(host: String, port: Int, timeout: TimeInterval) throws {
        var hints = addrinfo(ai_flags: AI_ADDRCONFIG, ai_family: AF_UNSPEC, ai_socktype: SOCK_STREAM,
                             ai_protocol: IPPROTO_TCP, ai_addrlen: 0, ai_canonname: nil, ai_addr: nil, ai_next: nil)
        var res: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, String(port), &hints, &res) == 0, let first = res else {
            throw SocketError.resolve(host)
        }
        defer { freeaddrinfo(res) }

        var lastError = String(localized: "unreachable")
        var ai: UnsafeMutablePointer<addrinfo>? = first
        while let a = ai {
            let s = socket(a.pointee.ai_family, a.pointee.ai_socktype, a.pointee.ai_protocol)
            if s >= 0 {
                // NOSIGPIPE: a write to a dropped peer returns EPIPE instead of killing the app.
                // NODELAY: input events are tiny and latency-sensitive, so don't let Nagle batch them.
                var on: Int32 = 1
                setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
                setsockopt(s, IPPROTO_TCP, TCP_NODELAY, &on, socklen_t(MemoryLayout<Int32>.size))
                // Connect in non-blocking mode so we can enforce our own timeout with poll(),
                // then switch back to blocking for normal I/O.
                let flags = fcntl(s, F_GETFL)
                _ = fcntl(s, F_SETFL, flags | O_NONBLOCK)
                let r = Darwin.connect(s, a.pointee.ai_addr, a.pointee.ai_addrlen)
                var ok = r == 0
                if !ok && errno == EINPROGRESS {
                    var pfd = pollfd(fd: s, events: Int16(POLLOUT), revents: 0)
                    if poll(&pfd, 1, Int32(timeout * 1000)) > 0 {
                        // Writable doesn't mean connected; SO_ERROR holds the real outcome.
                        var err: Int32 = 0
                        var len = socklen_t(MemoryLayout<Int32>.size)
                        getsockopt(s, SOL_SOCKET, SO_ERROR, &err, &len)
                        ok = err == 0
                        if !ok { lastError = String(cString: strerror(err)) }
                    } else {
                        lastError = String(localized: "timed out")
                    }
                } else if !ok {
                    lastError = String(cString: strerror(errno))
                }
                if ok {
                    _ = fcntl(s, F_SETFL, flags & ~O_NONBLOCK)
                    fd = s
                    return
                }
                Darwin.close(s)
            }
            ai = a.pointee.ai_next
        }
        throw SocketError.connect(lastError)
    }

    /// Closes the socket. `shutdown` first so a read blocked on another thread returns immediately.
    func close() {
        if fd >= 0 {
            shutdown(fd, SHUT_RDWR)
            Darwin.close(fd)
            fd = -1
        }
    }

    // MARK: - Reading

    /// Reads whatever the kernel has (at least one byte) into the free tail of the buffer.
    private func fill() throws {
        if bufStart == bufEnd { bufStart = 0; bufEnd = 0 }
        if bufEnd == buffer.count {
            // No room at the end: move the unread bytes to the front.
            let n = bufEnd - bufStart
            buffer.withUnsafeMutableBufferPointer { p in
                _ = memmove(p.baseAddress!, p.baseAddress! + bufStart, n)
            }
            bufStart = 0; bufEnd = n
        }
        guard fd >= 0 else { throw SocketError.closed }
        let n = buffer.withUnsafeMutableBufferPointer { p in
            Darwin.read(fd, p.baseAddress! + bufEnd, p.count - bufEnd)
        }
        if n == 0 { throw SocketError.closed }
        if n < 0 {
            if errno == EINTR { return }
            throw SocketError.io(String(cString: strerror(errno)))
        }
        bufEnd += n
    }

    /// Reads exactly `count` bytes, blocking until they arrive.
    func readBytes(_ count: Int) throws -> [UInt8] {
        var out = [UInt8]()
        out.reserveCapacity(count)
        try readInto(count: count) { chunk in out.append(contentsOf: chunk) }
        return out
    }

    /// Streams `count` bytes to `sink` in buffer-sized chunks without extra copies.
    func readInto(count: Int, _ sink: (UnsafeBufferPointer<UInt8>) throws -> Void) throws {
        var remaining = count
        while remaining > 0 {
            if bufStart == bufEnd { try fill() }
            let n = min(remaining, bufEnd - bufStart)
            try buffer.withUnsafeBufferPointer { p in
                try sink(UnsafeBufferPointer(rebasing: p[bufStart..<(bufStart + n)]))
            }
            bufStart += n
            remaining -= n
        }
    }

    /// Discards `count` bytes.
    func skip(_ count: Int) throws { try readInto(count: count) { _ in } }

    // RFB integers are big-endian ("network order") unless noted.

    func u8() throws -> UInt8 {
        if bufStart == bufEnd { try fill() }
        let v = buffer[bufStart]; bufStart += 1
        return v
    }
    func u16() throws -> UInt16 { let b = try readBytes(2); return UInt16(b[0]) << 8 | UInt16(b[1]) }
    func u32() throws -> UInt32 {
        let b = try readBytes(4)
        return UInt32(b[0]) << 24 | UInt32(b[1]) << 16 | UInt32(b[2]) << 8 | UInt32(b[3])
    }
    /// Little-endian 32-bit read without allocation (used for pixels, since we ask
    /// the server for little-endian pixel data).
    @inline(__always) func u32le() throws -> UInt32 {
        // Fast path when all four bytes are already buffered.
        if bufEnd - bufStart >= 4 {
            let v = UInt32(buffer[bufStart]) | UInt32(buffer[bufStart + 1]) << 8
                | UInt32(buffer[bufStart + 2]) << 16 | UInt32(buffer[bufStart + 3]) << 24
            bufStart += 4
            return v
        }
        let b = try readBytes(4)
        return UInt32(b[0]) | UInt32(b[1]) << 8 | UInt32(b[2]) << 16 | UInt32(b[3]) << 24
    }
    func s32() throws -> Int32 { Int32(bitPattern: try u32()) }

    // MARK: - Writing

    /// Writes all of `bytes`, retrying partial writes. Safe to call from any thread.
    func write(_ bytes: [UInt8]) throws {
        writeLock.lock(); defer { writeLock.unlock() }
        guard fd >= 0 else { throw SocketError.closed }
        var sent = 0
        while sent < bytes.count {
            let n = bytes.withUnsafeBufferPointer { p in
                Darwin.write(fd, p.baseAddress! + sent, bytes.count - sent)
            }
            if n < 0 {
                if errno == EINTR { continue }
                throw SocketError.io(String(cString: strerror(errno)))
            }
            sent += n
        }
    }
}

/// Big-endian helpers for building RFB messages.
extension Array where Element == UInt8 {
    mutating func appendU16(_ v: UInt16) { append(UInt8(v >> 8)); append(UInt8(v & 0xff)) }
    mutating func appendU32(_ v: UInt32) {
        append(UInt8(v >> 24)); append(UInt8((v >> 16) & 0xff)); append(UInt8((v >> 8) & 0xff)); append(UInt8(v & 0xff))
    }
}
