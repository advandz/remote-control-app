//
//  ContentView.swift
//  Remote Control
//
//  Copyright © 2026 Advandz Technologies, LLC.
//

import SwiftUI

// MARK: - Machine actions

/// Shared actions on a set of machines (toolbar, context menus, inspector).
@MainActor
struct MachineActions {
    let store: MachineStore
    let openWindow: OpenWindowAction

    /// Opens a control window for each machine that offers Screen Sharing.
    func control(_ ms: [Machine]) {
        // Capped at eight so a large selection can't flood the screen with windows.
        for m in ms.filter(\.canScreenShare).prefix(8) {
            openWindow(id: "screen", value: ScreenRequest(machineID: m.id, observe: false))
        }
        if ms.allSatisfy({ !$0.canScreenShare }) {
            ToastCenter.shared.show(String(localized: "Screen Sharing isn't available on the selection"), error: true)
        }
    }

    /// Observes one machine full size, or several in a multiview window.
    func observe(_ ms: [Machine]) {
        let vnc = ms.filter(\.canScreenShare)
        guard !vnc.isEmpty else {
            ToastCenter.shared.show(String(localized: "Screen Sharing isn't available on the selection"), error: true)
            return
        }
        if vnc.count == 1 {
            openWindow(id: "screen", value: ScreenRequest(machineID: vnc[0].id, observe: true))
        } else {
            openWindow(id: "multiview", value: vnc.map(\.id))
        }
    }

    /// Opens a multiview window for the machines that offer Screen Sharing.
    func multiview(_ ms: [Machine]) {
        let vnc = ms.filter(\.canScreenShare)
        guard !vnc.isEmpty else {
            ToastCenter.shared.show(String(localized: "Select computers with Screen Sharing"), error: true)
            return
        }
        openWindow(id: "multiview", value: vnc.map(\.id))
    }

    /// Opens an SSH terminal for each machine that offers SSH (at most eight, like `control`).
    func terminal(_ ms: [Machine]) {
        for m in ms.filter(\.canSSH).prefix(8) { openWindow(id: "terminal", value: m.id) }
        if ms.allSatisfy({ !$0.canSSH }) {
            ToastCenter.shared.show(String(localized: "SSH isn't available on the selection"), error: true)
        }
    }

    /// Opens the batch window to compose a command for the machines.
    func runCommand(_ ms: [Machine]) { openWindow(id: "batch", value: BatchRequest(ids: ms.map(\.id), mode: .command)) }

    /// Opens the batch window and runs a power action right away (callers confirm first).
    func power(_ ms: [Machine], _ action: PowerAction) {
        openWindow(id: "batch", value: BatchRequest(ids: ms.map(\.id), mode: .power(action.rawValue)))
    }

    /// Opens the batch window and turns curtain mode on or off.
    func curtain(_ ms: [Machine], on: Bool) {
        openWindow(id: "batch", value: BatchRequest(ids: ms.map(\.id), mode: .curtain(on)))
    }

    /// Opens the file transfer window for the machines.
    func files(_ ms: [Machine]) { openWindow(id: "files", value: ms.map(\.id)) }

    /// Sends Wake-on-LAN packets and reports how many were sent and which machines lack a MAC address.
    func wake(_ ms: [Machine]) {
        var sent = 0, missing = 0
        for m in ms {
            guard let mac = m.macAddress else { missing += 1; continue }
            do {
                try WakeOnLAN.wake(mac: mac, lastKnownAddress: m.address)
                sent += 1
            } catch {
                ToastCenter.shared.show(error.localizedDescription, error: true)
            }
        }
        if sent > 0 {
            ToastCenter.shared.show(
                sent == 1
                    ? String(localized: "Sent Wake-on-LAN to 1 computer")
                    : String(localized: "Sent Wake-on-LAN to \(sent) computers"),
                symbol: "sun.max"
            )
        }
        if missing > 0 {
            ToastCenter.shared.show(
                missing == 1
                    ? String(localized: "1 computer has no known MAC address")
                    : String(localized: "\(missing) computers have no known MAC address"),
                error: true
            )
        }
    }
}

// MARK: - Main window

/// The main window: sidebar of filters, the machine table, scan status and the inspector.
struct ContentView: View {
    @Environment(MachineStore.self) private var store
    @Environment(AppSettings.self) private var settings
    @Environment(\.openWindow) private var openWindow
    @State private var sidebar: SidebarItem? = .all
    @State private var selection = Set<UUID>()
    @State private var search = ""
    @State private var showInspector = false
    @State private var showAdd = false
    @State private var credentialTarget: CredentialTarget?
    /// Power action awaiting confirmation; non-nil shows the confirmation dialog.
    @State private var pendingPower: PowerAction?
    @State private var sortOrder = [KeyPathComparator(\Machine.address, comparator: IPComparator())]

    private var actions: MachineActions { MachineActions(store: store, openWindow: openWindow) }
    private var selected: [Machine] { store.machines.filter { selection.contains($0.id) } }
    /// Machines matching the sidebar filter and search, in table sort order.
    private var visible: [Machine] { store.filtered(sidebar, search: search).sorted(using: sortOrder) }

    var body: some View {
        NavigationSplitView {
            SidebarView(selection: $sidebar)
                .navigationSplitViewColumnWidth(min: 190, ideal: 225)
        } detail: {
            ZStack(alignment: .bottom) {
                MachineTable(
                    machines: visible,
                    selection: $selection,
                    sortOrder: $sortOrder,
                    actions: actions,
                    credentialTarget: $credentialTarget,
                    pendingPower: $pendingPower
                )
                .overlay {
                    if visible.isEmpty { emptyState }
                }
                // The pill stays after a scan to show its result; its close button then just dismisses it.
                if store.scanner.isScanning || !store.scanner.statusText.isEmpty {
                    GlassStatusPill(
                        text: store.scanner.statusText,
                        progress: store.scanner.isScanning ? store.scanner.progress : nil,
                        systemImage: store.scanner.isScanning ? "dot.radiowaves.left.and.right" : "checkmark.circle",
                        onCancel: store.scanner.isScanning ? { store.scanner.cancel() } : { store.scanner.statusText = "" }
                    )
                        .padding(.bottom, 18)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .overlay(alignment: .top) { ToastOverlay() }
            .animation(.smooth, value: store.scanner.isScanning)
            .animation(.smooth, value: ToastCenter.shared.current)
            .inspector(isPresented: $showInspector) {
                MachineInspector(ids: selection, credentialTarget: $credentialTarget)
                    .inspectorColumnWidth(min: 280, ideal: 320, max: 420)
            }
        }
        .searchable(text: $search, placement: .sidebar, prompt: "Name, address or MAC")
        .toolbar { toolbar }
        .sheet(isPresented: $showAdd) { AddMachineSheet() }
        .sheet(item: $credentialTarget) { t in CredentialsSheet(target: t) }
        .confirmationDialog(
            pendingPower.map {
                selected.count == 1
                    ? String(localized: "\($0.title) 1 computer?")
                    : String(localized: "\($0.title) \(selected.count) computers?")
            } ?? "",
            isPresented: Binding(get: { pendingPower != nil }, set: { if !$0 { pendingPower = nil } })
        ) {
            if let p = pendingPower {
                Button(p.title, role: .destructive) {
                    actions.power(selected, p)
                    pendingPower = nil
                }
            }
        } message: {
            Text("Runs over SSH. Restart and Shut Down need administrator rights (sudo on macOS and Linux).")
        }
        // First launch has nothing saved, so scan; otherwise just re-check the known machines.
        .task {
            if store.machines.isEmpty {
                store.startScan(settings: settings)
            } else {
                await store.refreshStatus()
            }
        }
    }

    /// Shown over the empty table: scan progress, or prompts to scan or add a computer.
    @ViewBuilder private var emptyState: some View {
        if store.scanner.isScanning {
            ContentUnavailableView(
                "Scanning…",
                systemImage: "dot.radiowaves.left.and.right",
                description: Text("Looking for computers with Screen Sharing, Apple Remote Desktop and SSH.")
            )
        } else {
            ContentUnavailableView {
                Label("No Computers", systemImage: "desktopcomputer.trianglebadge.exclamationmark")
            } description: {
                Text("Scan your local network or add a computer by address.")
            } actions: {
                HStack {
                    Button("Scan Network") { store.startScan(settings: settings) }.buttonStyle(.glassProminent)
                    Button("Add Computer…") { showAdd = true }.buttonStyle(.glass)
                }
            }
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            Button {
                store.scanner.isScanning ? store.scanner.cancel() : store.startScan(settings: settings)
            } label: {
                store.scanner.isScanning
                    ? Label("Stop Scan", systemImage: "stop.circle")
                    : Label("Scan", systemImage: "dot.radiowaves.left.and.right")
            }
            .help("Scan the local network (⇧⌘R)")
            Button { showAdd = true } label: { Label("Add", systemImage: "plus") }
                .help("Add a computer by address")
        }

        ToolbarItemGroup(placement: .primaryAction) {
            Button { actions.observe(selected) } label: { Label("Observe", systemImage: "eye") }
                .help("View screens without controlling them")
                .disabled(selected.isEmpty)
            Button { actions.control(selected) } label: { Label("Control", systemImage: "cursorarrow.rays") }
                .help("Control the screen")
                .disabled(selected.isEmpty)
            Button { actions.multiview(selected) } label: { Label("Multiview", systemImage: "square.grid.2x2") }
                .help("Watch several screens at once")
                .disabled(selected.isEmpty)
        }
        ToolbarSpacer(.fixed)
        ToolbarItemGroup(placement: .primaryAction) {
            Button { actions.terminal(selected) } label: { Label("Terminal", systemImage: "terminal") }
                .help("Open an SSH terminal")
                .disabled(selected.isEmpty)
            Button { actions.runCommand(selected) } label: {
                Label("Run Command", systemImage: "apple.terminal.on.rectangle")
            }
                .help("Send a UNIX command to the selected computers")
                .disabled(selected.isEmpty)
            Button { actions.files(selected) } label: {
                Label("Copy Files", systemImage: "arrow.left.arrow.right.square")
            }
                .help("Transfer files between computers")
                .disabled(selected.isEmpty)
        }
        ToolbarSpacer(.fixed)
        ToolbarItemGroup(placement: .primaryAction) {
            Button { actions.wake(selected) } label: { Label("Wake", systemImage: "sun.max") }
                .help("Send a Wake-on-LAN magic packet")
                .disabled(selected.isEmpty)
            Menu {
                ForEach(PowerAction.allCases) { p in
                    Button { pendingPower = p } label: { Label(p.title, systemImage: p.symbol) }
                }
                Divider()
                Button { actions.curtain(selected, on: true) } label: {
                    Label("Curtain On", systemImage: "eye.slash")
                }
                    .disabled(!selected.contains { $0.curtainSupport.isAvailable })
                Button { actions.curtain(selected, on: false) } label: { Label("Curtain Off", systemImage: "eye") }
                    .disabled(!selected.contains { $0.curtainSupport.isAvailable })
            } label: {
                Label("Power", systemImage: "power")
            }
            .help("Power and curtain actions")
            .disabled(selected.isEmpty)
        }
        ToolbarItem(placement: .primaryAction) {
            Button { showInspector.toggle() } label: { Label("Inspector", systemImage: "sidebar.trailing") }
        }
    }
}

/// Sorts IPv4 addresses numerically, so 10.0.0.9 comes before 10.0.0.10. Unparsable addresses
/// count as 0 (sorting first), and ties fall back to string order.
struct IPComparator: SortComparator {
    var order: SortOrder = .forward
    func compare(_ a: String, _ b: String) -> ComparisonResult {
        let x = NetworkInterfaceInfo.parseIP(a) ?? 0, y = NetworkInterfaceInfo.parseIP(b) ?? 0
        let r: ComparisonResult = x == y ? a.compare(b) : (x < y ? .orderedAscending : .orderedDescending)
        // Flip the result for reverse order; `.orderedSame` stays as is.
        return order == .forward ? r : (r == .orderedAscending ? .orderedDescending : (r == .orderedDescending ? .orderedAscending : r))
    }
}

// MARK: - Sidebar

/// Sidebar filters (all, online, saved, discovered, per platform, per group) with machine counts.
struct SidebarView: View {
    @Environment(MachineStore.self) private var store
    @Binding var selection: SidebarItem?

    var body: some View {
        List(selection: $selection) {
            Section("Computers") {
                row(.all, Text("All Computers"), "desktopcomputer", store.machines.count)
                row(.online, Text("Online"), "wifi", store.machines.filter(\.isOnline).count)
                row(.saved, Text("Saved"), "star", store.machines.filter(\.isSaved).count)
                row(
                    .discovered,
                    Text("Discovered"),
                    "dot.radiowaves.left.and.right",
                    store.machines.filter { !$0.isSaved }.count
                )
            }
            Section("Platforms") {
                ForEach([RemoteOS.macOS, .windows, .linux]) { os in
                    row(.os(os), Text(os.label), os.symbol, store.machines.filter { $0.os == os }.count)
                }
            }
            if !store.groups.isEmpty {
                Section("Groups") {
                    ForEach(store.groups, id: \.self) { g in
                        row(.group(g), Text(g), "folder", store.machines.filter { $0.group == g }.count)
                    }
                }
            }
        }
        .listStyle(.sidebar)
    }

    /// One sidebar entry with its machine count as a badge.
    func row(_ item: SidebarItem, _ title: Text, _ symbol: String, _ count: Int) -> some View {
        Label { title } icon: { Image(systemName: symbol) }
            .badge(count)
            .tag(item)
    }
}

// MARK: - Machine table

/// The sortable, multi-select table of machines with its context menu and double-click action.
struct MachineTable: View {
    @Environment(MachineStore.self) private var store
    var machines: [Machine]
    @Binding var selection: Set<UUID>
    @Binding var sortOrder: [KeyPathComparator<Machine>]
    var actions: MachineActions
    @Binding var credentialTarget: CredentialTarget?
    @Binding var pendingPower: PowerAction?

    var body: some View {
        Table(machines, selection: $selection, sortOrder: $sortOrder) {
            TableColumn("") { (m: Machine) in StatusDot(online: m.isOnline) }
                .width(14)
            TableColumn("Name", value: \Machine.name) { (m: Machine) in
                HStack(spacing: 8) {
                    OSIcon(os: m.os)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(m.displayName).fontWeight(.medium)
                        if let h = m.hostname, h != m.displayName {
                            Text(h).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if m.isSaved { Image(systemName: "star.fill").font(.caption2).foregroundStyle(.yellow) }
                }
            }
            .width(min: 180, ideal: 240)
            TableColumn("Address", value: \Machine.address, comparator: IPComparator()) { (m: Machine) in
                Text(m.address).monospacedDigit()
            }
            .width(min: 100, ideal: 120)
            TableColumn("Services") { (m: Machine) in ServiceBadges(services: m.services, compact: true) }
                .width(min: 120, ideal: 170)
            TableColumn("OS", value: \Machine.os.rawValue) { (m: Machine) in
                Text(m.osDetail.map { "\(m.os.label) · \($0)" } ?? m.os.label).foregroundStyle(.secondary)
            }
            .width(min: 70, ideal: 120)
            TableColumn("MAC Address") { (m: Machine) in
                Text(m.macAddress ?? "—").font(.system(.body, design: .monospaced)).foregroundStyle(.secondary)
            }
            .width(min: 120, ideal: 140)
            TableColumn("Last Seen") { (m: Machine) in
                Text(Machine.lastSeenText(m.lastSeen)).foregroundStyle(.secondary)
            }
            .width(min: 70, ideal: 90)
        }
        .contextMenu(forSelectionType: UUID.self) { ids in
            let ms = store.machines(Array(ids))
            if !ms.isEmpty { menu(ms) }
        } primaryAction: { ids in
            // Double-click: control the screen when possible, otherwise fall back to a terminal.
            let ms = store.machines(Array(ids))
            if ms.contains(where: \.canScreenShare) { actions.control(ms) } else { actions.terminal(ms) }
        }
    }

    /// Context menu for the clicked or selected machines.
    @ViewBuilder func menu(_ ms: [Machine]) -> some View {
        Button("Control") { actions.control(ms) }
        Button("Observe") { actions.observe(ms) }
        Button("Open in Multiview") { actions.multiview(ms) }
        Divider()
        Button("Open Terminal") { actions.terminal(ms) }
        Button("Run UNIX Command…") { actions.runCommand(ms) }
        Button("Copy Files…") { actions.files(ms) }
        Divider()
        Button("Wake") { actions.wake(ms) }
        Menu("Power") {
            ForEach(PowerAction.allCases) { p in Button(p.title) { pendingPower = p } }
        }
        Divider()
        if ms.count == 1 {
            Button("Screen Sharing Credentials…") {
                credentialTarget = CredentialTarget(machine: ms[0], kind: .screenSharing)
            }
            Button("SSH Credentials…") { credentialTarget = CredentialTarget(machine: ms[0], kind: .ssh) }
            Divider()
        }
        let ids = Set(ms.map(\.id))
        if ms.contains(where: { !$0.isSaved }) {
            Button("Save") { store.setSaved(ids, true) }
        } else {
            Button("Unsave") { store.setSaved(ids, false) }
        }
        Menu("Group") {
            ForEach(store.groups, id: \.self) { g in Button(g) { store.setGroup(ids, g) } }
            Button("None") { store.setGroup(ids, nil) }
        }
        Button("Copy Address") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(ms.map(\.address).joined(separator: "\n"), forType: .string)
        }
        Divider()
        Button("Remove", role: .destructive) { store.remove(ids) }
    }
}
