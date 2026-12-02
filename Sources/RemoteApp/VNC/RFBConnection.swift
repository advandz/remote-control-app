//
//  RFBConnection.swift
//  Remote Control
//
//  Copyright © 2026 Advandz Technologies, LLC.
//

import Foundation
import CoreGraphics

/// Failures specific to the RFB handshake and protocol, with user-facing descriptions.
enum RFBError: LocalizedError {
    case protocolError(String)
    case credentialsRequired(needsUsername: Bool)
    case authenticationFailed(String)
    case unsupportedSecurity([UInt8])

    var errorDescription: String? {
        switch self {
        case .protocolError(let m): return String(localized: "Protocol error: \(m)")
        case .credentialsRequired(let u):
            return u
                ? String(localized: "This computer requires a user name and password.")
                : String(localized: "This computer requires a password.")
        case .authenticationFailed(let m): return String(localized: "Authentication failed: \(m)")
        case .unsupportedSecurity(let types):
            let names = types.map { RFBConnection.securityTypeName($0) }.joined(separator: ", ")
            // Single localization key; can't be wrapped without changing it.
            return String(localized: "The server offers no supported security type (offered: \(names)). Supported: None, VNC Authentication, Apple Remote Desktop. Enable \"VNC password\" or classic VNC auth on the server.")
        }
    }
}

/// RFB (VNC) client connection supporting RFB 3.3/3.7/3.8 and Apple's 3.889,
/// security types None, VNC Auth and Apple Remote Desktop (DH), and encodings
/// Raw, CopyRect, RRE, Hextile, ZRLE plus the DesktopSize/LastRect pseudo-encodings.
///
/// All reading and decoding runs on a dedicated thread; events are delivered on the main queue.
final class RFBConnection {
    /// Connection parameters chosen by the caller.
    struct Options {
        var host: String
        var port: Int
        var username: String?
        var password: String?
        /// ClientInit shared flag: leave other viewers connected.
        var shared = true
        /// Minimum time between framebuffer update requests (0 = as fast as the server sends).
        var minUpdateInterval: TimeInterval = 0
        var preferZRLE = true
    }

    /// Notifications sent to `onEvent` on the main queue.
    enum Event {
        case status(String)
        case connected(name: String, width: Int, height: Int, appleServer: Bool)
        case resized(width: Int, height: Int)
        case frame(CGImage)
        case clipboard(String)
        case bell
        case closed(Error?)
    }

    /// Human-readable name for an RFB security type number (used in error messages).
    static func securityTypeName(_ t: UInt8) -> String {
        switch t {
        case 0: return String(localized: "Invalid")
        case 1: return String(localized: "None")
        case 2: return "VNC Authentication"
        case 5: return "RA2"
        case 6: return "RA2ne"
        case 16: return "Tight"
        case 18: return "TLS"
        case 19: return "VeNCrypt"
        case 30: return "Apple Remote Desktop"
        case 33, 35, 36: return "Apple (\(t))"
        default: return String(localized: "type \(Int(t))")
        }
    }

    let options: Options
    var onEvent: ((Event) -> Void)?

    private let socket = BlockingSocket()
    private var thread: Thread?
    /// Guards `_running`, `forceFullUpdate`, `framePending` and `frameDirty`.
    private let stateLock = NSLock()
    private var _running = false
    private var running: Bool {
        get { stateLock.withLock { _running } }
        set { stateLock.withLock { _running = newValue } }
    }

    /// Guards `fb`, which the reader thread writes and snapshots are taken from.
    private let fbLock = NSLock()
    private var fb = Framebuffer(width: 1, height: 1)
    private let zrle = ZRLEDecoder()
    private(set) var isAppleServer = false
    private var forceFullUpdate = false
    private var framePending = false   // an image is queued on main and not yet shown
    private var frameDirty = false     // framebuffer changed while an image was pending

    init(options: Options) { self.options = options }

    var framebufferSize: CGSize { fbLock.withLock { CGSize(width: fb.width, height: fb.height) } }

    /// Starts connecting on a background thread.
    func start() {
        running = true
        let t = Thread { [weak self] in self?.run() }
        t.name = "RFB \(options.host)"
        t.qualityOfService = .userInteractive
        thread = t
        t.start()
    }

    /// Stops the connection. Closing the socket unblocks the reader thread.
    func stop() {
        running = false
        socket.close()
    }

    private func emit(_ e: Event) {
        let handler = onEvent
        DispatchQueue.main.async { handler?(e) }
    }

    // MARK: - Main loop

    /// Thread entry point: connect, handshake, then process server messages until closed.
    private func run() {
        do {
            emit(.status(String(localized: "Connecting…")))
            try socket.connect(host: options.host, port: options.port, timeout: 8)
            emit(.status(String(localized: "Authenticating…")))
            try handshake()
            try messageLoop()
            emit(.closed(nil))
        } catch {
            // An error after stop() is just the socket being closed under us, not a failure.
            if running { emit(.closed(error)) } else { emit(.closed(nil)) }
        }
        running = false
        socket.close()
    }

    // MARK: - Handshake

    /// Version negotiation, security, ClientInit/ServerInit, then our pixel format and encodings.
    private func handshake() throws {
        // ProtocolVersion is always 12 bytes: "RFB 003.008\n".
        let versionBytes = try socket.readBytes(12)
        guard let version = String(bytes: versionBytes, encoding: .ascii), version.hasPrefix("RFB ") else {
            throw RFBError.protocolError(String(localized: "Not a VNC server"))
        }
        let parts = version.dropFirst(4).trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ".")
        let major = Int(parts.first ?? "3") ?? 3
        let minor = Int(parts.last ?? "3") ?? 3
        // macOS Screen Sharing announces "RFB 003.889"; we answer with 3.8, which it accepts.
        isAppleServer = minor == 889
        let useMinor: Int
        if major > 3 || minor >= 8 { useMinor = 8 } else if minor >= 7 { useMinor = 7 } else { useMinor = 3 }
        try socket.write(Array(String(format: "RFB 003.%03d\n", useMinor).utf8))

        var securityType: UInt8
        if useMinor == 3 {
            // RFB 3.3: the server picks the security type (u32); 0 means failure with a reason.
            // Only None and VNC Auth are usable here.
            let t = try socket.u32()
            if t == 0 { throw RFBError.protocolError(try readReason()) }
            securityType = UInt8(truncatingIfNeeded: t)
            if securityType == 30 || securityType > 2 { throw RFBError.unsupportedSecurity([securityType]) }
        } else {
            // RFB 3.7+: the server lists types and we choose. Prefer ARD when we have a user name,
            // then VNC Auth, then None; otherwise ask the user for the credentials that are needed.
            let count = Int(try socket.u8())
            if count == 0 { throw RFBError.protocolError(try readReason()) }
            let types = try socket.readBytes(count)
            NSLog("RFB %@ offers security types %@", options.host, types.map(String.init).joined(separator: ","))
            let hasUser = !(options.username ?? "").isEmpty
            let hasPassword = options.password != nil
            if types.contains(30) && hasUser && hasPassword { securityType = 30 }
            else if types.contains(2) && hasPassword { securityType = 2 }
            else if types.contains(1) { securityType = 1 }
            else if types.contains(30) { throw RFBError.credentialsRequired(needsUsername: true) }
            else if types.contains(2) { throw RFBError.credentialsRequired(needsUsername: false) }
            else { throw RFBError.unsupportedSecurity(types) }
            try socket.write([securityType])
        }

        switch securityType {
        case 1:
            break
        case 2:
            guard let password = options.password else { throw RFBError.credentialsRequired(needsUsername: false) }
            let challenge = try socket.readBytes(16)
            try socket.write(try RFBCrypto.vncAuthResponse(challenge: challenge, password: password))
        case 30:
            // ARD: generator (2 bytes), key length (u16), prime and server public key (key length each).
            let generator = try socket.readBytes(2)
            let keyLength = Int(try socket.u16())
            guard keyLength > 0, keyLength <= 1024 else {
                throw RFBError.protocolError(String(localized: "Bad ARD key length \(keyLength)"))
            }
            let prime = try socket.readBytes(keyLength)
            let peerKey = try socket.readBytes(keyLength)
            let resp = try RFBCrypto.ardAuthResponse(generator: generator, prime: prime, peerPublicKey: peerKey,
                                                     username: options.username ?? "", password: options.password ?? "")
            try socket.write(resp.credentials + resp.publicKey)
        default:
            throw RFBError.unsupportedSecurity([securityType])
        }

        // SecurityResult: before 3.8 it is omitted for None, and only 3.8 adds a failure reason.
        if securityType != 1 || useMinor >= 8 {
            let result = try socket.u32()
            if result != 0 {
                let reason = useMinor >= 8 ? ((try? readReason()) ?? "") : ""
                throw RFBError.authenticationFailed(
                    reason.isEmpty ? String(localized: "Incorrect user name or password.") : reason)
            }
        }

        // ClientInit
        try socket.write([options.shared ? 1 : 0])

        // ServerInit: width, height, pixel format (16 bytes), name length, name.
        let w = Int(try socket.u16())
        let h = Int(try socket.u16())
        _ = try socket.readBytes(16) // server pixel format, we override it
        let nameLen = Int(try socket.u32())
        // Cap the name at 64 KiB so a hostile length can't make us allocate gigabytes.
        let name = String(decoding: try socket.readBytes(min(nameLen, 1 << 16)), as: UTF8.self)
        if nameLen > 1 << 16 { try socket.skip(nameLen - (1 << 16)) }

        fbLock.withLock { fb.resize(width: w, height: h) }

        // SetPixelFormat: type 0 + 3 padding, then 32bpp, depth 24, little endian, true colour,
        // max 255 per channel, shifts R16 G8 B0, 3 padding. Matches Framebuffer's layout.
        var pf: [UInt8] = [0, 0, 0, 0]
        pf += [32, 24, 0, 1]
        pf.appendU16(255); pf.appendU16(255); pf.appendU16(255)
        pf += [16, 8, 0, 0, 0, 0]
        try socket.write(pf)

        // SetEncodings, in order of preference: 16 ZRLE, 5 Hextile, 2 RRE, 1 CopyRect, 0 Raw,
        // and pseudo-encodings -223 DesktopSize and -224 LastRect.
        var encodings: [Int32] = []
        if options.preferZRLE { encodings.append(16) }
        encodings += [5, 2, 1, 0, -223, -224]
        if !options.preferZRLE { encodings.append(16) }
        var enc: [UInt8] = [2, 0]   // message type 2, padding
        enc.appendU16(UInt16(encodings.count))
        for e in encodings { enc.appendU32(UInt32(bitPattern: e)) }
        try socket.write(enc)

        emit(.connected(name: name, width: w, height: h, appleServer: isAppleServer))
        try requestUpdate(incremental: false)
    }

    /// Reads a u32-length-prefixed failure reason string (capped at 4 KiB).
    private func readReason() throws -> String {
        let len = Int(try socket.u32())
        return String(decoding: try socket.readBytes(min(len, 4096)), as: UTF8.self)
    }

    // MARK: - Server messages

    /// Processes server-to-client messages until stopped or the socket fails.
    private func messageLoop() throws {
        while running {
            let type = try socket.u8()
            switch type {
            case 0: // FramebufferUpdate
                let start = Date()
                try readFramebufferUpdate()
                deliverFrame()
                if options.minUpdateInterval > 0 {
                    let elapsed = Date().timeIntervalSince(start)
                    let wait = options.minUpdateInterval - elapsed
                    if wait > 0 { Thread.sleep(forTimeInterval: wait) }
                }
                // Ask for the next update only after handling this one, so the server never
                // runs ahead of us.
                let full = stateLock.withLock { () -> Bool in let f = forceFullUpdate; forceFullUpdate = false; return f }
                try requestUpdate(incremental: !full)
            case 1: // SetColourMapEntries – ignore (we use true colour)
                _ = try socket.u8()             // padding
                _ = try socket.u16()            // first colour
                let n = Int(try socket.u16())
                try socket.skip(n * 6)          // R, G, B as u16 each
            case 2: // Bell
                emit(.bell)
            case 3: // ServerCutText: 3 padding, length, Latin-1 text
                try socket.skip(3)
                let len = Int(try socket.u32())
                let bytes = try socket.readBytes(len)
                emit(.clipboard(String(bytes.map { Character(Unicode.Scalar($0)) })))
            default:
                throw RFBError.protocolError(String(localized: "Unknown server message type \(Int(type))"))
            }
        }
    }

    /// Decodes all rectangles of one FramebufferUpdate into `fb` while holding `fbLock`.
    private func readFramebufferUpdate() throws {
        _ = try socket.u8()   // padding
        let count = Int(try socket.u16())
        fbLock.lock()
        defer { fbLock.unlock() }
        for _ in 0..<count {
            let x = Int(try socket.u16()), y = Int(try socket.u16())
            let w = Int(try socket.u16()), h = Int(try socket.u16())
            let encoding = try socket.s32()
            switch encoding {
            case 0: try decodeRaw(x, y, w, h)
            case 1: // CopyRect: just the source position
                let sx = Int(try socket.u16()), sy = Int(try socket.u16())
                fb.copyRect(srcX: sx, srcY: sy, x: x, y: y, w: w, h: h)
            case 2: try decodeRRE(x, y, w, h)
            case 5: try decodeHextile(x, y, w, h)
            case 16: try zrle.decode(socket: socket, fb: fb, x: x, y: y, w: w, h: h)
            case -223: // DesktopSize: w/h carry the new screen size
                fb.resize(width: w, height: h)
                emit(.resized(width: w, height: h))
            case -224: // LastRect: no more rectangles, even if `count` said otherwise
                return
            default:
                throw RFBError.protocolError(String(localized: "Unsupported encoding \(Int(encoding))"))
            }
        }
    }

    // MARK: - Decoders

    /// Reads one pixel in our negotiated format and forces it opaque.
    @inline(__always) private func pixel() throws -> UInt32 {
        try socket.u32le() | 0xFF000000
    }

    /// Reused scratch row for Raw decoding.
    private var rowBuffer = [UInt8]()

    /// Raw encoding: w×h pixels, row by row. Each row is read in full (to keep the
    /// stream in sync) and then copied, clipped, into the framebuffer.
    private func decodeRaw(_ x: Int, _ y: Int, _ w: Int, _ h: Int) throws {
        let rowBytes = w * 4
        if rowBuffer.count < rowBytes { rowBuffer = [UInt8](repeating: 0, count: rowBytes) }
        for row in 0..<h {
            var filled = 0
            try socket.readInto(count: rowBytes) { chunk in
                rowBuffer.withUnsafeMutableBufferPointer { dst in
                    _ = memcpy(dst.baseAddress! + filled, chunk.baseAddress!, chunk.count)
                }
                filled += chunk.count
            }
            let dy = y + row
            guard dy >= 0, dy < fb.height, x < fb.width else { continue }
            let count = min(w, fb.width - x)
            rowBuffer.withUnsafeBytes { src in
                _ = memcpy(fb.pixels + dy * fb.width + x, src.baseAddress!, count * 4)
            }
        }
    }

    /// RRE: subrectangle count, background pixel, then (pixel, x, y, w, h) per subrectangle.
    private func decodeRRE(_ x: Int, _ y: Int, _ w: Int, _ h: Int) throws {
        let n = Int(try socket.u32())
        fb.fill(x: x, y: y, w: w, h: h, color: try pixel())
        for _ in 0..<n {
            let c = try pixel()
            let sx = Int(try socket.u16()), sy = Int(try socket.u16())
            let sw = Int(try socket.u16()), sh = Int(try socket.u16())
            fb.fill(x: x + sx, y: y + sy, w: sw, h: sh, color: c)
        }
    }

    /// Hextile: 16×16 tiles, left to right, top to bottom, each starting with a
    /// subencoding mask. Background and foreground colours carry over between tiles.
    private func decodeHextile(_ rx: Int, _ ry: Int, _ rw: Int, _ rh: Int) throws {
        var bg: UInt32 = 0xFF000000, fg: UInt32 = 0xFFFFFFFF
        var ty = 0
        while ty < rh {
            let th = min(16, rh - ty)
            var tx = 0
            while tx < rw {
                let tw = min(16, rw - tx)
                let ox = rx + tx, oy = ry + ty
                // Bits: 1 Raw, 2 BackgroundSpecified, 4 ForegroundSpecified,
                // 8 AnySubrects, 16 SubrectsColoured.
                let sub = try socket.u8()
                if sub & 1 != 0 {
                    for j in 0..<th { for i in 0..<tw { fb.set(ox + i, oy + j, try pixel()) } }
                } else {
                    if sub & 2 != 0 { bg = try pixel() }
                    fb.fill(x: ox, y: oy, w: tw, h: th, color: bg)
                    if sub & 4 != 0 { fg = try pixel() }
                    if sub & 8 != 0 {
                        let n = Int(try socket.u8())
                        let coloured = sub & 16 != 0
                        for _ in 0..<n {
                            // Position and size are packed as nibbles; sizes are stored minus one.
                            let c = coloured ? try pixel() : fg
                            let xy = try socket.u8(), wh = try socket.u8()
                            fb.fill(x: ox + Int(xy >> 4), y: oy + Int(xy & 15),
                                    w: Int(wh >> 4) + 1, h: Int(wh & 15) + 1, color: c)
                        }
                    }
                }
                tx += 16
            }
            ty += 16
        }
    }

    // MARK: - Frame delivery

    /// Coalesces frames: at most one snapshot is in flight to the main thread; changes
    /// made meanwhile are delivered as soon as it has been displayed.
    private func deliverFrame() {
        let shouldMake = stateLock.withLock { () -> Bool in
            if framePending { frameDirty = true; return false }
            framePending = true
            return true
        }
        if shouldMake { makeAndEmitFrame() }
    }

    /// Snapshots the framebuffer and sends it to the main thread.
    private func makeAndEmitFrame() {
        guard let image = fbLock.withLock({ fb.makeImage() }) else {
            stateLock.withLock { framePending = false }
            return
        }
        let handler = onEvent
        DispatchQueue.main.async { [weak self] in
            handler?(.frame(image))
            self?.frameConsumed()
        }
    }

    /// Called on main after a frame is shown; sends a fresh one if the framebuffer changed meanwhile.
    private func frameConsumed() {
        let again = stateLock.withLock { () -> Bool in
            framePending = false
            if frameDirty { frameDirty = false; framePending = true; return true }
            return false
        }
        if again { DispatchQueue.global(qos: .userInteractive).async { [weak self] in self?.makeAndEmitFrame() } }
    }

    // MARK: - Client → server

    /// FramebufferUpdateRequest for the whole screen: type 3, incremental flag, x, y, w, h.
    private func requestUpdate(incremental: Bool) throws {
        let (w, h) = fbLock.withLock { (fb.width, fb.height) }
        var msg: [UInt8] = [3, incremental ? 1 : 0]
        msg.appendU16(0); msg.appendU16(0)
        msg.appendU16(UInt16(clamping: w)); msg.appendU16(UInt16(clamping: h))
        try socket.write(msg)
    }

    /// Makes the next update request non-incremental, so the server resends the whole screen.
    func requestFullRefresh() {
        stateLock.withLock { forceFullUpdate = true }
    }

    /// PointerEvent: type 5, button mask (bit 0 left, 1 middle, 2 right, 3–6 wheel), x, y.
    func sendPointer(x: Int, y: Int, buttons: UInt8) {
        var msg: [UInt8] = [5, buttons]
        msg.appendU16(UInt16(clamping: max(0, x)))
        msg.appendU16(UInt16(clamping: max(0, y)))
        try? socket.write(msg)
    }

    /// KeyEvent: type 4, down flag, 2 padding, keysym.
    func sendKey(_ keysym: UInt32, down: Bool) {
        var msg: [UInt8] = [4, down ? 1 : 0, 0, 0]
        msg.appendU32(keysym)
        try? socket.write(msg)
    }

    /// ClientCutText: type 6, 3 padding, length, text.
    func sendClipboard(_ text: String) {
        // RFB cut text is Latin-1; anything outside it becomes "?".
        let latin1 = text.unicodeScalars.map { $0.value < 256 ? UInt8($0.value) : UInt8(ascii: "?") }
        var msg: [UInt8] = [6, 0, 0, 0]
        msg.appendU32(UInt32(latin1.count))
        msg += latin1
        try? socket.write(msg)
    }
}
