//
//  DemoData.swift
//  Remote Control
//
//  Copyright © 2026 Advandz Technologies, LLC.
//

import Foundation

/// `--demo` launch mode: a made-up fleet of computers for screenshots and trying the app out.
/// Nothing is scanned, probed or saved while it's on; add `--light` or `--dark` to pick the appearance.
enum DemoData {
    static let isEnabled = CommandLine.arguments.contains("--demo")

    /// The demo fleet: a mix of Macs, Linux and Windows machines, some offline or unsaved.
    static var machines: [Machine] {
        let now = Date()
        func m(_ name: String, _ address: String, _ os: RemoteOS, _ detail: String?, _ services: ServiceSet,
               mac: String, group: String?, online: Bool = true, saved: Bool = true, seen: TimeInterval = 0) -> Machine {
            var machine = Machine(name: name, address: address)
            machine.hostname = name.lowercased().replacingOccurrences(of: " ", with: "-") + ".local"
            machine.os = os
            machine.osDetail = detail
            machine.services = services
            machine.macAddress = mac
            machine.group = group
            machine.isSaved = saved
            machine.isOnline = online
            machine.lastSeen = now.addingTimeInterval(-seen)
            if services.contains(.ard) { machine.rfbVersion = "003.889" }
            return machine
        }
        return [
            m("Design Studio iMac", "10.0.1.21", .macOS, "macOS", [.ard, .vnc, .ssh], mac: "a2:3c:5e:10:21:01", group: "Studio"),
            m("Mac Studio Render", "10.0.1.22", .macOS, "macOS", [.ard, .vnc, .ssh, .smb], mac: "a2:3c:5e:10:22:02", group: "Studio"),
            m("Edit Bay MacBook Pro", "10.0.1.23", .macOS, "macOS", [.ard, .vnc], mac: "a2:3c:5e:10:23:03", group: "Studio",
              online: false, seen: 3 * 3600),
            m("Build Mac mini", "10.0.1.30", .macOS, "macOS", [.ard, .vnc, .ssh], mac: "a2:3c:5e:10:30:04", group: "Servers"),
            m("Ubuntu Web Server", "10.0.1.40", .linux, "Ubuntu", [.vnc, .ssh], mac: "a2:3c:5e:10:40:05", group: "Servers"),
            m("Debian NAS", "10.0.1.41", .linux, "Debian", [.ssh, .smb], mac: "a2:3c:5e:10:41:06", group: "Servers"),
            m("Fedora Dev Box", "10.0.1.42", .linux, "Fedora", [.vnc, .ssh], mac: "a2:3c:5e:10:42:07", group: nil),
            m("Front Desk PC", "10.0.1.50", .windows, "OpenSSH for Windows", [.vnc, .ssh, .rdp, .smb],
              mac: "a2:3c:5e:10:50:08", group: "Office"),
            m("Accounts Workstation", "10.0.1.51", .windows, "OpenSSH for Windows", [.vnc, .ssh, .rdp],
              mac: "a2:3c:5e:10:51:09", group: "Office", online: false, seen: 26 * 3600),
            m("Reception MacBook Air", "10.0.1.52", .macOS, "macOS", [.ard, .vnc], mac: "a2:3c:5e:10:52:0a", group: "Office"),
            m("Raspberry Pi Kiosk", "10.0.1.60", .linux, "Raspbian", [.vnc, .ssh], mac: "a2:3c:5e:10:60:0b", group: nil, saved: false),
        ]
    }
}
