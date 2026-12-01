//
//  Machine.swift
//  Remote Control
//
//  Copyright © 2026 Advandz Technologies, LLC.
//

import Foundation
import SwiftUI

enum RemoteOS: String, Codable, CaseIterable, Identifiable {
    case macOS, windows, linux, unknown
    var id: String { rawValue }

    var label: String {
        switch self {
        case .macOS: return "macOS"
        case .windows: return "Windows"
        case .linux: return "Linux"
        case .unknown: return String(localized: "Unknown")
        }
    }

    var symbol: String {
        switch self {
        case .macOS: return "apple.logo"
        case .windows: return "pc"
        case .linux: return "server.rack"
        case .unknown: return "desktopcomputer"
        }
    }

    var tint: Color {
        switch self {
        case .macOS: return .gray
        case .windows: return .blue
        case .linux: return .orange
        case .unknown: return .secondary
        }
    }
}

struct ServiceSet: OptionSet, Codable, Hashable {
    let rawValue: Int
    static let ssh = ServiceSet(rawValue: 1 << 0)
    static let vnc = ServiceSet(rawValue: 1 << 1)
    static let ard = ServiceSet(rawValue: 1 << 2)
    static let rdp = ServiceSet(rawValue: 1 << 3)
    static let smb = ServiceSet(rawValue: 1 << 4)
    static let afp = ServiceSet(rawValue: 1 << 5)

    var labels: [(String, String)] {
        var out: [(String, String)] = []
        if contains(.ard) { out.append(("ARD", "apple.logo")) }
        if contains(.vnc) { out.append(("VNC", "display")) }
        if contains(.ssh) { out.append(("SSH", "terminal")) }
        if contains(.rdp) { out.append(("RDP", "pc")) }
        if contains(.smb) { out.append(("SMB", "folder")) }
        if contains(.afp) { out.append(("AFP", "folder")) }
        return out
    }
}

struct Machine: Identifiable, Codable, Hashable {
    var id = UUID()
    var name: String
    var address: String
    var hostname: String?
    var macAddress: String?
    var os: RemoteOS = .unknown
    var osDetail: String?
    var services: ServiceSet = []
    var vncPort: Int = 5900
    var sshPort: Int = 22
    var sshBanner: String?
    var rfbVersion: String?
    var username: String?
    var sshKeyPath: String?
    var group: String?
    var isSaved = false
    var lastSeen: Date?
    var notes: String = ""
    var commandAsControl: Bool?

    /// Not persisted: populated by scans/status checks.
    var isOnline = false

    enum CodingKeys: String, CodingKey {
        case id, name, address, hostname, macAddress, os, osDetail, services, vncPort, sshPort, sshBanner,
             rfbVersion, username, sshKeyPath, group, isSaved, lastSeen, notes, commandAsControl
    }

    var displayName: String { name.isEmpty ? (hostname ?? address) : name }
    var canScreenShare: Bool { services.contains(.vnc) || services.contains(.ard) }
    var canSSH: Bool { services.contains(.ssh) }
    var isAppleScreenSharing: Bool { services.contains(.ard) || rfbVersion == "003.889" }

    var curtainSupport: CurtainSupport {
        guard canSSH else { return .unsupported(String(localized: "Curtain mode is driven over SSH, which isn't available on this computer.")) }
        switch os {
        case .linux: return .supported
        case .windows: return .bestEffort
        case .macOS: return .unsupported(String(localized: "macOS only offers curtain mode through Apple's private Remote Desktop extension, which third-party clients can't use."))
        case .unknown: return .unsupported(String(localized: "Set the operating system for this computer to enable curtain mode."))
        }
    }
}

enum CurtainSupport: Equatable {
    case supported, bestEffort
    case unsupported(String)

    var isAvailable: Bool { if case .unsupported = self { return false }; return true }
    var reason: String {
        switch self {
        case .supported: return String(localized: "Blanks the remote display and locks local input (X11).")
        case .bestEffort: return String(localized: "Turns the remote monitor off. Local input on Windows may wake it.")
        case .unsupported(let r): return r
        }
    }
}

enum SidebarItem: Hashable, Identifiable {
    case all, saved, discovered, online, os(RemoteOS), group(String)
    var id: String {
        switch self {
        case .all: return "all"
        case .saved: return "saved"
        case .discovered: return "discovered"
        case .online: return "online"
        case .os(let o): return "os-\(o.rawValue)"
        case .group(let g): return "group-\(g)"
        }
    }
}
