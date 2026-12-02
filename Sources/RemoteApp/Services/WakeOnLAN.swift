//
//  WakeOnLAN.swift
//  Remote Control
//
//  Copyright © 2026 Advandz Technologies, LLC.
//

import Foundation
import Darwin

/// Wakes sleeping machines by broadcasting a Wake-on-LAN "magic packet" over UDP.
enum WakeOnLAN {
    enum WOLError: LocalizedError {
        case invalidMAC(String), socket(String)
        var errorDescription: String? {
            switch self {
            case .invalidMAC(let m): return String(localized: "Invalid MAC address “\(m)”")
            case .socket(let m): return String(localized: "Could not send magic packet: \(m)")
            }
        }
    }

    /// Parses a MAC address in any common notation (`aa:bb:…`, `aa-bb-…`, `aabb.ccdd…`) into six bytes.
    static func parseMAC(_ s: String) -> [UInt8]? {
        let hex = s.filter { $0.isHexDigit }
        guard hex.count == 12 else { return nil }
        var out: [UInt8] = []
        var i = hex.startIndex
        while i < hex.endIndex {
            let j = hex.index(i, offsetBy: 2)
            guard let b = UInt8(hex[i..<j], radix: 16) else { return nil }
            out.append(b); i = j
        }
        return out
    }

    /// Sends the magic packet to the global broadcast and every local subnet broadcast on ports 9 and 7.
    /// Also sends it to `lastKnownAddress` when that's on a local subnet, which reaches the machine directly
    /// while this Mac still has it in its ARP cache.
    static func wake(mac: String, lastKnownAddress: String? = nil) throws {
        guard let bytes = parseMAC(mac) else { throw WOLError.invalidMAC(mac) }
        // Magic packet: six 0xFF bytes followed by the target MAC repeated 16 times (102 bytes).
        var packet = [UInt8](repeating: 0xFF, count: 6)
        for _ in 0..<16 { packet += bytes }

        let s = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard s >= 0 else { throw WOLError.socket(String(cString: strerror(errno))) }
        defer { close(s) }
        var on: Int32 = 1
        // Sending to a broadcast address fails with EACCES unless SO_BROADCAST is set.
        setsockopt(s, SOL_SOCKET, SO_BROADCAST, &on, socklen_t(MemoryLayout<Int32>.size))

        // 255.255.255.255 only goes out of the primary interface, so each subnet's own broadcast is added too.
        var destinations: Set<UInt32> = [0xFFFFFFFF]
        for iface in NetworkInterfaceInfo.current() {
            destinations.insert(iface.broadcast)
            if let addr = lastKnownAddress.flatMap(NetworkInterfaceInfo.parseIP),
               addr & iface.netmask == iface.address & iface.netmask {
                destinations.insert(addr)
            }
        }
        var sentAny = false
        for dest in destinations {
            // 9 (discard) and 7 (echo) are the conventional Wake-on-LAN ports; the NIC ignores the port,
            // but relays and firewalls may only pass one of them.
            for port: UInt16 in [9, 7] {
                var sa = sockaddr_in()
                sa.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
                sa.sin_family = sa_family_t(AF_INET)
                sa.sin_port = port.bigEndian
                sa.sin_addr.s_addr = dest.bigEndian
                let n = withUnsafePointer(to: &sa) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        sendto(s, packet, packet.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
                if n == packet.count { sentAny = true }
            }
        }
        // Succeed if at least one destination took the packet; some interfaces reject broadcasts.
        if !sentAny { throw WOLError.socket(String(cString: strerror(errno))) }
    }
}
