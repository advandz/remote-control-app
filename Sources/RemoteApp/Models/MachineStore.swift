//
//  MachineStore.swift
//  Remote Control
//
//  Copyright © 2026 Advandz Technologies, LLC.
//

import Foundation
import Observation

/// The list of known machines (saved and discovered), persisted as JSON in Application Support.
@MainActor
@Observable
final class MachineStore {
    static let shared = MachineStore()

    var machines: [Machine] = []
    var scanner = NetworkScanner()

    /// `~/Library/Application Support/Remote Control/machines.json`, created on first use.
    private let fileURL: URL = {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = support.appendingPathComponent("Remote Control", isDirectory: true)
        // Carry over data saved under the app's earlier names ("Remote", "RemoteApp").
        for old in ["Remote", "RemoteApp"] where !FileManager.default.fileExists(atPath: dir.path) {
            let legacy = support.appendingPathComponent(old, isDirectory: true)
            if FileManager.default.fileExists(atPath: legacy.appendingPathComponent("machines.json").path) {
                try? FileManager.default.moveItem(at: legacy, to: dir)
            }
        }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("machines.json")
    }()

    init() { load() }

    // MARK: - Lookup

    func machine(_ id: UUID) -> Machine? { machines.first { $0.id == id } }
    func machines(_ ids: [UUID]) -> [Machine] { ids.compactMap(machine) }

    /// Distinct non-empty group names, sorted.
    var groups: [String] {
        Array(Set(machines.compactMap { $0.group }.filter { !$0.isEmpty })).sorted()
    }

    /// Machines matching a sidebar filter and a search string (name, address, hostname or MAC).
    func filtered(_ item: SidebarItem?, search: String) -> [Machine] {
        var list: [Machine]
        switch item ?? .all {
        case .all: list = machines
        case .saved: list = machines.filter(\.isSaved)
        case .discovered: list = machines.filter { !$0.isSaved }
        case .online: list = machines.filter(\.isOnline)
        case .os(let os): list = machines.filter { $0.os == os }
        case .group(let g): list = machines.filter { $0.group == g }
        }
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        if !q.isEmpty {
            list = list.filter {
                $0.displayName.lowercased().contains(q) || $0.address.contains(q)
                    || ($0.hostname ?? "").lowercased().contains(q) || ($0.macAddress ?? "").lowercased().contains(q)
            }
        }
        return list
    }

    // MARK: - Editing

    /// Replaces the machine with the same ID, or appends it if it's new.
    func update(_ machine: Machine) {
        if let i = machines.firstIndex(where: { $0.id == machine.id }) {
            machines[i] = machine
        } else {
            machines.append(machine)
        }
        save()
    }

    func add(_ machine: Machine) {
        var m = machine
        m.isSaved = true
        machines.append(m)
        save()
    }

    /// Removes machines along with their stored passwords.
    func remove(_ ids: Set<UUID>) {
        for id in ids {
            KeychainService.delete(kind: .screenSharing, account: id.uuidString)
            KeychainService.delete(kind: .ssh, account: id.uuidString)
        }
        machines.removeAll { ids.contains($0.id) }
        save()
    }

    func setSaved(_ ids: Set<UUID>, _ saved: Bool) {
        for i in machines.indices where ids.contains(machines[i].id) { machines[i].isSaved = saved }
        save()
    }

    func setGroup(_ ids: Set<UUID>, _ group: String?) {
        for i in machines.indices where ids.contains(machines[i].id) { machines[i].group = group }
        save()
    }

    // MARK: - Scanning

    /// Merges a scan result into the list, matching by MAC first (DHCP addresses change), then by address.
    /// Fields the scan didn't find are left as they were.
    func merge(_ host: DiscoveredHost) {
        let idx = machines.firstIndex { m in
            if let mac = host.macAddress, let mm = m.macAddress, mac == mm { return true }
            return m.address == host.address
        }
        var m = idx.map { machines[$0] } ?? Machine(name: "", address: host.address)
        m.address = host.address
        if let h = host.hostname, !h.isEmpty { m.hostname = h }
        if m.name.isEmpty, let n = host.bonjourName ?? host.hostname { m.name = n.replacingOccurrences(of: ".local", with: "") }
        if let mac = host.macAddress { m.macAddress = mac }
        if !host.services.isEmpty { m.services = host.services }
        if let b = host.sshBanner { m.sshBanner = b }
        if let r = host.rfbVersion { m.rfbVersion = r }
        // Don't override an OS the user set on a saved machine.
        if host.os != .unknown && (m.os == .unknown || !m.isSaved) { m.os = host.os }
        if let d = host.osDetail { m.osDetail = d }
        if let p = host.vncPort { m.vncPort = p }
        m.isOnline = true
        m.lastSeen = Date()
        if let idx { machines[idx] = m } else { machines.append(m) }
    }

    /// Marks every machine whose address wasn't seen in the last scan as offline.
    func markOffline(except seen: Set<String>) {
        for i in machines.indices where !seen.contains(machines[i].address) { machines[i].isOnline = false }
    }

    /// Fills in a MAC address learned from the ARP table, without overwriting a known one.
    func setMAC(address: String, mac: String) {
        for i in machines.indices where machines[i].address == address && machines[i].macAddress == nil {
            machines[i].macAddress = mac
        }
    }

    func startScan(settings: AppSettings) {
        if DemoData.isEnabled { return }
        scanner.start(settings: settings, store: self)
    }

    /// Quick reachability check of known machines: online if any of SSH, VNC, ARD (3283) or SMB (445) answers.
    func refreshStatus() async {
        if DemoData.isEnabled { return }
        let targets = machines.map {
            ($0.id, $0.address, $0.canSSH ? $0.sshPort : 22, $0.canScreenShare ? $0.vncPort : 5900)
        }
        await withTaskGroup(of: (UUID, Bool).self) { group in
            for (id, address, sshPort, vncPort) in targets {
                group.addTask {
                    let open = await PortProbe.probe(host: address, ports: [sshPort, vncPort, 3283, 445], timeout: 0.8)
                    return (id, !open.isEmpty)
                }
            }
            for await (id, online) in group {
                if let i = machines.firstIndex(where: { $0.id == id }) {
                    machines[i].isOnline = online
                    if online { machines[i].lastSeen = Date() }
                }
            }
        }
        save()
    }

    // MARK: - Persistence

    func load() {
        if DemoData.isEnabled { machines = DemoData.machines; return }
        guard let data = try? Data(contentsOf: fileURL),
              let list = try? JSONDecoder().decode([Machine].self, from: data) else { return }
        machines = list
    }

    func save() {
        if DemoData.isEnabled { return }
        // Persist saved machines plus discovered ones from the last scan.
        guard let data = try? JSONEncoder().encode(machines) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
