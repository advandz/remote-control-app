//
//  RFBClientTests.swift
//  Remote Control
//
//  Copyright © 2026 Advandz Technologies, LLC.
//

import XCTest
import Darwin
import zlib
@testable import RemoteApp

/// End-to-end test of RFBConnection against an in-process fake VNC server
/// (RFB 3.8, VNC auth, Raw + Hextile + ZRLE + CopyRect).
final class RFBClientTests: XCTestCase {

    // MARK: - Fake server

    /// A one-shot VNC server on a random loopback port that sends a scripted handshake and two updates.
    final class FakeServer {
        let listenFD: Int32
        let port: Int
        var authOK = false
        var error: String?

        init() {
            let lfd = socket(AF_INET, SOCK_STREAM, 0)
            var on: Int32 = 1
            setsockopt(lfd, SOL_SOCKET, SO_REUSEADDR, &on, 4)
            var sa = sockaddr_in()
            sa.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            sa.sin_family = sa_family_t(AF_INET)
            sa.sin_addr.s_addr = inet_addr("127.0.0.1")
            sa.sin_port = 0
            // Port 0 lets the kernel pick a free port; getsockname reports which.
            _ = withUnsafePointer(to: &sa) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.bind(lfd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            Darwin.listen(lfd, 1)
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            _ = withUnsafeMutablePointer(to: &sa) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(lfd, $0, &len) }
            }
            listenFD = lfd
            port = Int(UInt16(bigEndian: sa.sin_port))
        }

        /// Reads exactly `n` bytes, or fewer if the client closes the connection.
        func readN(_ fd: Int32, _ n: Int) -> [UInt8] {
            var buf = [UInt8](repeating: 0, count: n)
            var got = 0
            while got < n {
                let r = buf.withUnsafeMutableBytes { read(fd, $0.baseAddress! + got, n - got) }
                if r <= 0 { return Array(buf[0..<got]) }
                got += r
            }
            return buf
        }
        func send(_ fd: Int32, _ b: [UInt8]) { _ = b.withUnsafeBytes { write(fd, $0.baseAddress!, b.count) } }

        /// A 32-bit little-endian pixel (BGRX), matching the pixel format the client asks for.
        static func px(_ r: UInt8, _ g: UInt8, _ b: UInt8) -> [UInt8] { [b, g, r, 0] }
        /// A 3-byte ZRLE "CPIXEL": the padding byte is dropped when depth is 24 or less.
        static func cpx(_ r: UInt8, _ g: UInt8, _ b: UInt8) -> [UInt8] { [b, g, r] }

        /// Compresses with a sync flush, keeping `stream` open: ZRLE uses one zlib stream for the whole connection.
        func deflateSync(_ input: [UInt8], stream: inout z_stream) -> [UInt8] {
            var input = input
            var out = [UInt8](repeating: 0, count: input.count + 1024)
            let produced: Int = input.withUnsafeMutableBufferPointer { inp in
                out.withUnsafeMutableBufferPointer { o in
                    stream.next_in = inp.baseAddress; stream.avail_in = uInt(inp.count)
                    stream.next_out = o.baseAddress; stream.avail_out = uInt(o.count)
                    deflate(&stream, Z_SYNC_FLUSH)
                    return o.count - Int(stream.avail_out)
                }
            }
            return Array(out[0..<produced])
        }

        /// Serves one client: version, VNC auth, ServerInit, then two framebuffer updates.
        func run(password: String) {
            let fd = accept(listenFD, nil, nil)
            defer { close(fd); close(listenFD) }
            send(fd, Array("RFB 003.008\n".utf8))
            _ = readN(fd, 12)
            // Offer one security type: 2 (VNC authentication).
            send(fd, [1, 2])
            guard readN(fd, 1) == [2] else { error = "client did not pick VNC auth"; return }
            let challenge = (0..<16).map { _ in UInt8.random(in: 0...255) }
            send(fd, challenge)
            let resp = readN(fd, 16)
            authOK = resp == (try? RFBCrypto.vncAuthResponse(challenge: challenge, password: password))
            send(fd, [0, 0, 0, authOK ? 0 : 1])
            if !authOK { send(fd, [0, 0, 0, 3] + Array("bad".utf8)); return }
            _ = readN(fd, 1) // ClientInit
            var si: [UInt8] = []
            si.appendU16(100); si.appendU16(80)
            // Pixel format: 32 bpp, depth 24, little-endian, true colour, RGB max 255, shifts 16/8/0.
            si += [32, 24, 0, 1, 0, 255, 0, 255, 0, 255, 16, 8, 0, 0, 0, 0]
            si.appendU32(4); si += Array("Fake".utf8)
            send(fd, si)
            _ = readN(fd, 20)                 // SetPixelFormat
            let encHdr = readN(fd, 4)         // SetEncodings header
            _ = readN(fd, (Int(encHdr[2]) << 8 | Int(encHdr[3])) * 4)
            _ = readN(fd, 10)                 // FramebufferUpdateRequest

            var msg: [UInt8] = [0, 0]
            msg.appendU16(4)
            // 1) Raw 2x2 at (0,0): blue
            msg.appendU16(0); msg.appendU16(0); msg.appendU16(2); msg.appendU16(2); msg.appendU32(0)
            for _ in 0..<4 { msg += Self.px(0, 0, 255) }
            // 2) Hextile 16x16 at (10,10): bg red, one fg white subrect at (2,3) size 4x5
            msg.appendU16(10); msg.appendU16(10); msg.appendU16(16); msg.appendU16(16); msg.appendU32(5)
            // Subencoding flags: BackgroundSpecified | ForegroundSpecified | AnySubrects.
            msg += [2 | 4 | 8]
            msg += Self.px(255, 0, 0)
            msg += Self.px(255, 255, 255)
            // One subrect: position as x<<4|y, size as (w-1)<<4|(h-1).
            msg += [1, (2 << 4) | 3, (3 << 4) | 4]
            // 3) ZRLE 64x64 at (30,10): one tile, packed palette (2 colours) top half green, bottom half yellow
            // Subencoding 2 = 2-colour packed palette, 1 bit per pixel, 8 bytes per 64-pixel row.
            var tile: [UInt8] = [2]
            tile += Self.cpx(0, 255, 0) + Self.cpx(255, 255, 0)
            for row in 0..<64 { tile += [UInt8](repeating: row < 32 ? 0x00 : 0xFF, count: 8) }
            var zs = z_stream()
            deflateInit_(&zs, Z_DEFAULT_COMPRESSION, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
            let z = deflateSync(tile, stream: &zs)
            msg.appendU16(30); msg.appendU16(10); msg.appendU16(64); msg.appendU16(64); msg.appendU32(16)
            msg.appendU32(UInt32(z.count)); msg += z
            // 4) CopyRect: copy 2x2 blue at (0,0) to (90,70)
            msg.appendU16(90); msg.appendU16(70); msg.appendU16(2); msg.appendU16(2); msg.appendU32(1)
            msg.appendU16(0); msg.appendU16(0)
            send(fd, msg)
            // Second update proves the zlib stream persists: plain RLE tile, all magenta.
            _ = readN(fd, 10)
            var tile2: [UInt8] = [1]
            tile2 += Self.cpx(255, 0, 255)
            let z2 = deflateSync(tile2, stream: &zs)
            var msg2: [UInt8] = [0, 0]
            msg2.appendU16(1)
            msg2.appendU16(0); msg2.appendU16(40); msg2.appendU16(8); msg2.appendU16(8); msg2.appendU32(16)
            msg2.appendU32(UInt32(z2.count)); msg2 += z2
            send(fd, msg2)
            deflateEnd(&zs)
            _ = readN(fd, 10)
            Thread.sleep(forTimeInterval: 0.3)
        }
    }

    // MARK: - Tests

    /// RGB of one pixel in a frame from the client.
    static func pixel(_ img: CGImage, _ x: Int, _ y: Int) -> (UInt8, UInt8, UInt8) {
        let data = img.dataProvider!.data! as Data
        let o = y * img.bytesPerRow + x * 4
        return (data[o + 2], data[o + 1], data[o])  // BGRX → RGB
    }

    /// Connects, authenticates and decodes every supported encoding into the right pixels.
    func testFakeServerEndToEnd() throws {
        let server = FakeServer()
        let t = Thread { server.run(password: "pa55") }
        t.start()

        var opts = RFBConnection.Options(host: "127.0.0.1", port: server.port)
        opts.password = "pa55"
        let conn = RFBConnection(options: opts)
        var frames: [CGImage] = []
        var connectedName: String?
        let done = expectation(description: "two frames")
        conn.onEvent = { e in
            switch e {
            case .connected(let name, let w, let h, _):
                connectedName = name
                XCTAssertEqual(w, 100); XCTAssertEqual(h, 80)
            case .frame(let img):
                frames.append(img)
                if frames.count == 2 { done.fulfill() }
            case .closed(let err):
                if let err, frames.count < 2 { XCTFail("closed: \(err.localizedDescription)"); done.fulfill() }
            default: break
            }
        }
        conn.start()
        wait(for: [done], timeout: 10)
        conn.stop()

        XCTAssertTrue(server.authOK)
        XCTAssertEqual(connectedName, "Fake")
        guard frames.count == 2 else { return }
        let f1 = frames[0]
        XCTAssertTrue(Self.pixel(f1, 0, 0) == (0, 0, 255), "raw")
        XCTAssertTrue(Self.pixel(f1, 10, 10) == (255, 0, 0), "hextile bg")
        XCTAssertTrue(Self.pixel(f1, 13, 14) == (255, 255, 255), "hextile subrect")
        XCTAssertTrue(Self.pixel(f1, 18, 20) == (255, 0, 0), "hextile outside subrect")
        XCTAssertTrue(Self.pixel(f1, 35, 15) == (0, 255, 0), "zrle top")
        XCTAssertTrue(Self.pixel(f1, 35, 60) == (255, 255, 0), "zrle bottom")
        XCTAssertTrue(Self.pixel(f1, 91, 71) == (0, 0, 255), "copyrect")
        XCTAssertTrue(Self.pixel(frames[1], 3, 43) == (255, 0, 255), "zrle second update (persistent stream)")
    }

    /// A rejected password surfaces as `authenticationFailed` with the server's reason string.
    func testWrongPasswordReportsAuthFailure() {
        let server = FakeServer()
        let t = Thread { server.run(password: "right") }
        t.start()
        var opts = RFBConnection.Options(host: "127.0.0.1", port: server.port)
        opts.password = "wrong"
        let conn = RFBConnection(options: opts)
        let done = expectation(description: "closed")
        conn.onEvent = { e in
            if case .closed(let err) = e {
                if case .authenticationFailed(let m)? = err as? RFBError { XCTAssertEqual(m, "bad") }
                else { XCTFail("unexpected \(String(describing: err))") }
                done.fulfill()
            }
        }
        conn.start()
        wait(for: [done], timeout: 10)
    }

    /// Optional live check against this Mac's Screen Sharing: set RFB_LIVE=1.
    /// Uses a non-existent account so no real account is affected.
    func testLiveAppleServerHandshake() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["RFB_LIVE"] == "1")
        var opts = RFBConnection.Options(host: "127.0.0.1", port: 5900)
        opts.username = "remoteapp-nonexistent-user"
        opts.password = "invalid"
        let conn = RFBConnection(options: opts)
        let done = expectation(description: "closed")
        conn.onEvent = { e in
            if case .closed(let err) = e {
                print("LIVE RESULT:", String(describing: err), err?.localizedDescription ?? "")
                if case .authenticationFailed? = err as? RFBError {} else {
                    XCTFail("expected auth failure, got \(String(describing: err))")
                }
                done.fulfill()
            }
        }
        conn.start()
        wait(for: [done], timeout: 20)
    }
}
