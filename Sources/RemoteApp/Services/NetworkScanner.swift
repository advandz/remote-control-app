//
//  NetworkScanner.swift
//  Remote Control
//
//  Copyright © 2026 Advandz Technologies, LLC.
//

import Foundation
import Network
import Darwin
import Observation

// MARK: - Discovery types

/// What a scan learned about one address. Merged into `MachineStore` as a `Machine`.
struct DiscoveredHost {
    var address: String
    var hostname: String?
    var bonjourName: String?
    var macAddress: String?
    var services: ServiceSet = []
    var sshBanner: String?
    var rfbVersion: String?
    var vncPort: Int?
    var os: RemoteOS = .unknown
    var osDetail: String?
}

/// An active IPv4 interface on this Mac. Addresses are `UInt32` in host byte order so subnet maths is simple.
struct NetworkInterfaceInfo: Hashable {
    var name: String
    var address: UInt32   // host byte order
    var netmask: UInt32
    var broadcast: UInt32 { (address & netmask) | ~netmask }
    var prefix: Int { netmask.nonzeroBitCount }

    /// Formats a host-order address as dotted quad.
    static func ipString(_ v: UInt32) -> String {
        "\(v >> 24 & 255).\(v >> 16 & 255).\(v >> 8 & 255).\(v & 255)"
    }

    /// Parses a dotted-quad IPv4 address; nil for anything else (including IPv6 and hostnames).
    static func parseIP(_ s: String) -> UInt32? {
        let p = s.split(separator: ".").compactMap { UInt32($0) }
        guard p.count == 4, p.allSatisfy({ $0 < 256 }) else { return nil }
        return p[0] << 24 | p[1] << 16 | p[2] << 8 | p[3]
    }


    /// The Mac's up, non-loopback IPv4 interfaces that lead to a real LAN.
    static func current() -> [NetworkInterfaceInfo] {
        var out: [NetworkInterfaceInfo] = []
        var ifap: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifap) == 0, let first = ifap else { return [] }
        defer { freeifaddrs(ifap) }
        var p: UnsafeMutablePointer<ifaddrs>? = first
        while let i = p {
            defer { p = i.pointee.ifa_next }
            let flags = Int32(i.pointee.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0,
                  let addr = i.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET),
                  let mask = i.pointee.ifa_netmask else { continue }
            let name = String(cString: i.pointee.ifa_name)
            // Skip AirDrop/peer-to-peer (awdl, llw), internal (anpi), access point (ap) and tunnel
            // (utun, gif, stf) interfaces, which don't lead to LAN machines worth scanning.
            if ["awdl", "llw", "anpi", "ap", "utun", "gif", "stf"].contains(where: { name.hasPrefix($0) }) { continue }
            let a = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                UInt32(bigEndian: $0.pointee.sin_addr.s_addr)
            }
            let m = mask.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                UInt32(bigEndian: $0.pointee.sin_addr.s_addr)
            }
            if a >> 16 == 0xA9FE { continue } // link-local 169.254/16
            out.append(NetworkInterfaceInfo(name: name, address: a, netmask: m))
        }
        return out
    }
}

// MARK: - Probing

/// TCP connect probes and banner grabbing using non-blocking BSD sockets.
/// Raw sockets let all of a host's ports be probed at once with a single `poll` call.
enum PortProbe {
    private static let queue = DispatchQueue(label: "probe", qos: .userInitiated, attributes: .concurrent)

    /// Returns the ports on `host` that accept a TCP connection within `timeout`.
    static func probe(host: String, ports: [Int], timeout: TimeInterval) async -> Set<Int> {
        await withCheckedContinuation { cont in
            queue.async { cont.resume(returning: probeSync(host: host, ports: ports, timeout: timeout)) }
        }
    }

    /// Blocking version of `probe`: starts a non-blocking connect on every port, then polls them together.
    static func probeSync(host: String, ports: [Int], timeout: TimeInterval) -> Set<Int> {
        guard let ip = NetworkInterfaceInfo.parseIP(host) ?? resolveIPv4(host) else { return [] }
        var fds: [(Int32, Int)] = []
        for port in ports {
            let s = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
            guard s >= 0 else { continue }
            var on: Int32 = 1
            // Don't let a reset connection raise SIGPIPE and kill the app.
            setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
            _ = fcntl(s, F_SETFL, fcntl(s, F_GETFL) | O_NONBLOCK)
            var sa = sockaddr_in()
            sa.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            sa.sin_family = sa_family_t(AF_INET)
            sa.sin_port = in_port_t(UInt16(port).bigEndian)
            sa.sin_addr.s_addr = ip.bigEndian
            let r = withUnsafePointer(to: &sa) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    connect(s, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            // A non-blocking connect normally returns EINPROGRESS; the outcome arrives via poll.
            if r == 0 || errno == EINPROGRESS { fds.append((s, port)) } else { close(s) }
        }
        defer { for (s, _) in fds { close(s) } }
        var open = Set<Int>()
        var pending = fds
        let deadline = Date().addingTimeInterval(timeout)
        while !pending.isEmpty {
            let remaining = deadline.timeIntervalSinceNow
            if remaining <= 0 { break }
            // A socket becomes writable once its connect finishes, successfully or not.
            var pfds = pending.map { pollfd(fd: $0.0, events: Int16(POLLOUT), revents: 0) }
            let n = poll(&pfds, nfds_t(pfds.count), Int32(remaining * 1000))
            if n <= 0 { break }
            var still: [(Int32, Int)] = []
            for (i, p) in pfds.enumerated() {
                if p.revents != 0 {
                    var err: Int32 = 0
                    var len = socklen_t(MemoryLayout<Int32>.size)
                    // SO_ERROR tells a completed connect (0) from a refused or unreachable one.
                    getsockopt(p.fd, SOL_SOCKET, SO_ERROR, &err, &len)
                    if err == 0 { open.insert(pending[i].1) }
                } else {
                    still.append(pending[i])
                }
            }
            pending = still
        }
        return open
    }

    /// Resolves a hostname to its first IPv4 address.
    static func resolveIPv4(_ host: String) -> UInt32? {
        var hints = addrinfo(ai_flags: 0, ai_family: AF_INET, ai_socktype: SOCK_STREAM, ai_protocol: 0,
                             ai_addrlen: 0, ai_canonname: nil, ai_addr: nil, ai_next: nil)
        var res: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &res) == 0, let r = res else { return nil }
        defer { freeaddrinfo(res) }
        return r.pointee.ai_addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
            UInt32(bigEndian: $0.pointee.sin_addr.s_addr)
        }
    }

    /// Reads the first line a server sends (SSH and RFB both speak first).
    static func banner(host: String, port: Int, timeout: TimeInterval) async -> String? {
        await withCheckedContinuation { cont in
            queue.async {
                let s = BlockingSocket()
                guard (try? s.connect(host: host, port: port, timeout: timeout)) != nil else {
                    return cont.resume(returning: nil)
                }
                // The reads below block; closing the socket from a timer unblocks them if the server stays silent.
                let timer = DispatchWorkItem { s.close() }
                queue.asyncAfter(deadline: .now() + timeout * 2, execute: timer)
                var bytes: [UInt8] = []
                while bytes.count < 255, let b = try? s.u8() {
                    if b == 0x0a { break }
                    bytes.append(b)
                }
                timer.cancel()
                s.close()
                let str = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                cont.resume(returning: str.isEmpty ? nil : str)
            }
        }
    }

    /// Hostname from a PTR lookup via the system resolver, or nil if there's no record.
    static func reverseDNS(_ ip: String) async -> String? {
        await withCheckedContinuation { cont in
            queue.async {
                var sa = sockaddr_in()
                sa.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
                sa.sin_family = sa_family_t(AF_INET)
                guard let v = NetworkInterfaceInfo.parseIP(ip) else { return cont.resume(returning: nil) }
                sa.sin_addr.s_addr = v.bigEndian
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                let r = withUnsafePointer(to: &sa) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        // NI_NAMEREQD: fail rather than return the address itself as text.
                        getnameinfo($0, socklen_t(MemoryLayout<sockaddr_in>.size), &host, socklen_t(host.count), nil, 0, NI_NAMEREQD)
                    }
                }
                cont.resume(returning: r == 0 ? String(cString: host) : nil)
            }
        }
    }
}

// MARK: - ARP and OS detection

/// The Mac's ARP cache, which holds the MAC address of every LAN host the scan just talked to.
/// MAC addresses are needed for Wake-on-LAN and for matching a machine whose DHCP address changed.
enum ARPTable {
    /// Parses `arp -an` into IP → MAC.
    static func read() async -> [String: String] {
        let result = await ProcessRunner.run("/usr/sbin/arp", ["-an"], timeout: 10)
        var map: [String: String] = [:]
        for line in result.stdout.split(separator: "\n") {
            // ? (192.168.1.5) at aa:bb:cc:dd:ee:ff on en0 ifscope [ethernet]
            guard let open = line.firstIndex(of: "("), let close = line.firstIndex(of: ")"),
                  let atRange = line.range(of: " at ") else { continue }
            let ip = String(line[line.index(after: open)..<close])
            let rest = line[atRange.upperBound...]
            let mac = String(rest.prefix { $0 != " " })
            // Skip unresolved entries and the broadcast address.
            guard mac.contains(":"), mac != "(incomplete)", mac != "ff:ff:ff:ff:ff:ff" else { continue }
            map[ip] = normalizeMAC(mac)
        }
        return map
    }

    /// `arp` prints octets without leading zeros (`a:b:c:…`); pad them and lowercase so MACs compare equal.
    static func normalizeMAC(_ s: String) -> String {
        s.split(whereSeparator: { $0 == ":" || $0 == "-" })
            .map { $0.count == 1 ? "0\($0)" : String($0) }
            .joined(separator: ":").lowercased()
    }
}

/// Guesses a host's OS from its open ports and banners. Most specific evidence first: Apple's RFB version
/// or ARD/AFP means a Mac; the SSH banner often names Windows or a Linux distro; then fall back to ports.
enum OSFingerprint {
    static func classify(_ h: DiscoveredHost) -> (RemoteOS, String?) {
        let banner = (h.sshBanner ?? "").lowercased()
        let distros = [
            "ubuntu", "debian", "raspbian", "fedora", "centos", "red hat", "rhel", "arch", "alpine", "suse", "freebsd", "synology"
        ]
        if h.rfbVersion == "003.889" || h.services.contains(.ard) || h.services.contains(.afp) {
            return (.macOS, nil)
        }
        if banner.contains("windows") { return (.windows, "OpenSSH for Windows") }
        if let d = distros.first(where: { banner.contains($0) }) { return (.linux, d.capitalized) }
        if banner.contains("dropbear") { return (.linux, "Dropbear") }
        if h.services.contains(.rdp) { return (.windows, nil) }
        if h.services.contains(.ssh) { return (.linux, nil) }
        if h.services.contains(.smb) && !h.services.contains(.ssh) { return (.windows, nil) }
        return (.unknown, nil)
    }
}

// MARK: - Scanner

/// Sweeps the local subnets (or the user's custom ranges) for remote-access services, alongside a
/// Bonjour browse, and merges what it finds into `MachineStore`. Publishes progress for the UI.
@MainActor
@Observable
final class NetworkScanner {
    var isScanning = false
    var progress: Double = 0
    var scanned = 0
    var total = 0
    var foundCount = 0
    var statusText = ""
    var lastError: String?

    private var task: Task<Void, Never>?
    private var bonjour: BonjourBrowser?

    /// SSH, VNC (two displays), ARD, RDP, SMB and AFP.
    static let basePorts = [22, 5900, 5901, 3283, 3389, 445, 548]

    func cancel() {
        task?.cancel()
        bonjour?.stop()
        isScanning = false
        statusText = String(localized: "Scan cancelled")
    }

    /// Parses the custom ranges setting: single addresses, CIDR blocks (/16 to /32) and ranges such as
    /// `10.0.0.10-10.0.0.60` or the shorthand `10.0.0.10-60`. Separated by commas, spaces or newlines.
    nonisolated static func parseRanges(_ text: String) -> [UInt32] {
        var out: [UInt32] = []
        for raw in text.split(whereSeparator: { $0 == "," || $0 == "\n" || $0 == " " }) {
            let part = String(raw)
            if part.contains("/") {
                let comps = part.split(separator: "/")
                // Nothing bigger than a /16, to keep a typo from queueing millions of probes.
                guard comps.count == 2, let base = NetworkInterfaceInfo.parseIP(String(comps[0])),
                      let bits = Int(comps[1]), bits >= 16, bits <= 32 else { continue }
                let mask: UInt32 = bits == 0 ? 0 : ~UInt32(0) << UInt32(32 - bits)
                let net = base & mask
                let count = UInt32(1) << UInt32(32 - bits)
                // /31 and /32 have no network or broadcast address to skip.
                if count <= 2 { out.append(base); continue }
                for i in 1..<(count - 1) { out.append(net + i) }
            } else if part.contains("-") {
                let comps = part.split(separator: "-")
                guard comps.count == 2, let a = NetworkInterfaceInfo.parseIP(String(comps[0])) else { continue }
                // The end may be a full address or just the last octet.
                let b = NetworkInterfaceInfo.parseIP(String(comps[1])) ?? (UInt32(comps[1]).map { (a & 0xFFFFFF00) | $0 })
                guard let b, b >= a, b - a < 65536 else { continue }
                for v in a...b { out.append(v) }
            } else if let ip = NetworkInterfaceInfo.parseIP(part) {
                out.append(ip)
            }
        }
        return out
    }

    /// Every host address on the Mac's own subnets (at most a /22 each), excluding the Mac itself.
    nonisolated static func defaultTargets() -> [UInt32] {
        var out: [UInt32] = []
        let ifaces = NetworkInterfaceInfo.current()
        let own = Set(ifaces.map(\.address))
        for iface in ifaces {
            // Limit very large subnets to the /22 around our address.
            let mask = iface.prefix < 22 ? ~UInt32(0) << 10 : iface.netmask
            let net = iface.address & mask
            let count = ~mask
            guard count > 1 else { continue }
            for i in 1..<count where !own.contains(net + i) { out.append(net + i) }
        }
        return Array(Set(out)).sorted()
    }

    /// Starts a scan unless one is already running. Results are merged into `store` as they arrive.
    func start(settings: AppSettings, store: MachineStore) {
        guard !isScanning else { return }
        let custom = Self.parseRanges(settings.customRanges)
        let targets = (custom.isEmpty ? Self.defaultTargets() : custom).map(NetworkInterfaceInfo.ipString)
        guard !targets.isEmpty else {
            lastError = String(localized: "No active IPv4 network interface found.")
            return
        }
        var ports = Self.basePorts
        ports += settings.extraPorts.split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        let timeout = settings.scanTimeout
        let concurrency = max(4, settings.scanConcurrency)

        isScanning = true
        lastError = nil
        progress = 0; scanned = 0; foundCount = 0
        total = targets.count
        statusText = String(localized: "Scanning \(targets.count) addresses…")

        if settings.useBonjour {
            let b = BonjourBrowser { [weak store] found in
                guard let store else { return }
                var host = DiscoveredHost(address: found.address)
                host.bonjourName = found.name
                host.services = found.services
                if found.services.contains(.vnc) { host.vncPort = found.port == 5900 ? nil : found.port }
                // Each Bonjour result carries one service; keep what's already known so the merge
                // doesn't replace the machine's full service set with just this one.
                if let existing = store.machines.first(where: { $0.address == found.address }) {
                    host.services.formUnion(existing.isOnline ? existing.services : [])
                    host.rfbVersion = existing.rfbVersion
                    host.sshBanner = existing.sshBanner
                }
                let (os, detail) = OSFingerprint.classify(host)
                host.os = os; host.osDetail = detail
                store.merge(host)
            }
            bonjour = b
            b.start()
        }

        task = Task { [weak self] in
            var seen = Set<String>()
            await withTaskGroup(of: DiscoveredHost?.self) { group in
                var iterator = targets.makeIterator()
                // Keep at most `concurrency` hosts in flight, adding one as each finishes.
                func addNext() -> Bool {
                    guard let ip = iterator.next() else { return false }
                    group.addTask { await Self.scanHost(ip, ports: ports, timeout: timeout) }
                    return true
                }
                for _ in 0..<concurrency { if !addNext() { break } }
                while let result = await group.next() {
                    if Task.isCancelled { group.cancelAll(); break }
                    guard let self else { break }
                    self.scanned += 1
                    self.progress = Double(self.scanned) / Double(max(1, self.total))
                    if let host = result {
                        seen.insert(host.address)
                        self.foundCount += 1
                        store.merge(host)
                    }
                    _ = addNext()
                }
            }
            guard let self, !Task.isCancelled else { return }
            self.statusText = String(localized: "Resolving hardware addresses…")
            // The probes just filled the ARP cache, so this is the moment to read MAC addresses.
            let arp = await ARPTable.read()
            for (ip, mac) in arp { store.setMAC(address: ip, mac: mac) }
            // Give Bonjour a moment to finish resolving.
            try? await Task.sleep(for: .seconds(1.5))
            self.bonjour?.stop()
            let bonjourSeen = Set(self.bonjour?.foundAddresses ?? [])
            store.markOffline(except: seen.union(bonjourSeen))
            store.save()
            self.isScanning = false
            self.progress = 1
            self.statusText = String(localized: "Found \(self.foundCount + bonjourSeen.subtracting(seen).count) computers")
        }
    }

    /// Probes one address. Returns nil if no port answered; otherwise grabs SSH and RFB banners and a
    /// hostname, and fingerprints the OS.
    nonisolated static func scanHost(_ ip: String, ports: [Int], timeout: TimeInterval) async -> DiscoveredHost? {
        let open = await PortProbe.probe(host: ip, ports: ports, timeout: timeout)
        guard !open.isEmpty else { return nil }
        var h = DiscoveredHost(address: ip)
        if open.contains(22) { h.services.insert(.ssh) }
        if open.contains(5900) || open.contains(5901) {
            h.services.insert(.vnc)
            if !open.contains(5900) { h.vncPort = 5901 }
        }
        if open.contains(3283) { h.services.insert(.ard) }
        if open.contains(3389) { h.services.insert(.rdp) }
        if open.contains(445) { h.services.insert(.smb) }
        if open.contains(548) { h.services.insert(.afp) }

        let vncPort = h.vncPort ?? 5900
        let hasVNC = h.services.contains(.vnc)
        async let sshBanner: String? = open.contains(22) ? PortProbe.banner(host: ip, port: 22, timeout: 1.5) : nil
        async let rfbBanner: String? = hasVNC ? PortProbe.banner(host: ip, port: vncPort, timeout: 1.5) : nil
        async let name = PortProbe.reverseDNS(ip)
        h.sshBanner = await sshBanner
        if let rfb = await rfbBanner, rfb.hasPrefix("RFB ") {
            h.rfbVersion = String(rfb.dropFirst(4))
            // Apple's Screen Sharing answers with RFB 003.889.
            if h.rfbVersion == "003.889" { h.services.insert(.ard) }
        }
        var resolved = await name
        // Home routers often have no PTR records; Macs and many Linux boxes still answer over mDNS.
        if resolved == nil { resolved = await MulticastDNS.reverseLookup(ip) }
        h.hostname = resolved.map { $0.hasSuffix(".") ? String($0.dropLast()) : $0 }
        let (os, detail) = OSFingerprint.classify(h)
        h.os = os
        h.osDetail = detail
        return h
    }
}

// MARK: - Multicast DNS

/// Reverse lookup over multicast DNS (legacy unicast query to 224.0.0.251:5353),
/// used when the regular resolver has no PTR record for a LAN address.
enum MulticastDNS {
    /// The `.local` name for `ip`, or nil if nothing answers within `timeout`.
    static func reverseLookup(_ ip: String, timeout: TimeInterval = 1.0) async -> String? {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .utility).async { cont.resume(returning: lookupSync(ip, timeout: timeout)) }
        }
    }

    /// Sends one PTR query for `<reversed ip>.in-addr.arpa` and waits for the first answer.
    static func lookupSync(_ ip: String, timeout: TimeInterval) -> String? {
        let octets = ip.split(separator: ".")
        guard octets.count == 4 else { return nil }
        // DNS header: arbitrary ID, no flags, one question, no other records.
        var q: [UInt8] = [0x12, 0x34, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0]
        for label in octets.reversed().map(String.init) + ["in-addr", "arpa"] {
            q.append(UInt8(label.utf8.count)); q += Array(label.utf8)
        }
        // Root label, type PTR (12), class IN with the unicast-response (QU) bit set so the answer
        // comes straight back to this socket instead of being multicast.
        q += [0, 0, 12, 0x80, 1]

        let s = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard s >= 0 else { return nil }
        defer { close(s) }
        var tv = timeval(tv_sec: Int(timeout), tv_usec: Int32((timeout - floor(timeout)) * 1_000_000))
        setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var sa = sockaddr_in()
        sa.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        sa.sin_family = sa_family_t(AF_INET)
        sa.sin_port = UInt16(5353).bigEndian
        sa.sin_addr.s_addr = inet_addr("224.0.0.251")
        let sent = withUnsafePointer(to: &sa) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                sendto(s, q, q.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard sent == q.count else { return nil }
        var buf = [UInt8](repeating: 0, count: 1500)
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let n = recv(s, &buf, buf.count, 0)
            // Timeout, error, or nothing past the 12-byte header.
            if n <= 12 { return nil }
            if let name = parsePTR(Array(buf[0..<n])) { return name }
        }
        return nil
    }

    /// Reads a DNS name at `offset`, following compression pointers, and moves `offset` past it.
    /// Hops are capped so a malicious packet with a pointer loop can't hang the scan.
    private static func readName(_ p: [UInt8], _ offset: inout Int) -> String? {
        var labels: [String] = []
        var pos = offset
        var jumped = false
        var hops = 0
        while pos < p.count {
            let len = Int(p[pos])
            if len == 0 { pos += 1; break }
            // Top two bits set: a 14-bit pointer to a name elsewhere in the packet.
            if len & 0xC0 == 0xC0 {
                guard pos + 1 < p.count, hops < 16 else { return nil }
                // After a pointer the name ends here for the caller, wherever the pointer leads.
                if !jumped { offset = pos + 2 }
                pos = (len & 0x3F) << 8 | Int(p[pos + 1])
                jumped = true; hops += 1
                continue
            }
            guard pos + 1 + len <= p.count else { return nil }
            labels.append(String(decoding: p[(pos + 1)..<(pos + 1 + len)], as: UTF8.self))
            pos += 1 + len
        }
        if !jumped { offset = pos }
        return labels.joined(separator: ".")
    }

    /// Skips the question section and returns the target of the first PTR answer.
    static func parsePTR(_ p: [UInt8]) -> String? {
        let qd = Int(p[4]) << 8 | Int(p[5])
        let an = Int(p[6]) << 8 | Int(p[7])
        var off = 12
        // Each question is a name followed by type and class (4 bytes).
        for _ in 0..<qd { guard readName(p, &off) != nil else { return nil }; off += 4 }
        for _ in 0..<an {
            // Each answer: name, then type (2), class (2), TTL (4), data length (2), data.
            guard readName(p, &off) != nil, off + 10 <= p.count else { return nil }
            let type = Int(p[off]) << 8 | Int(p[off + 1])
            let rdlen = Int(p[off + 8]) << 8 | Int(p[off + 9])
            off += 10
            if type == 12 {
                var o = off
                return readName(p, &o)
            }
            off += rdlen
        }
        return nil
    }
}
