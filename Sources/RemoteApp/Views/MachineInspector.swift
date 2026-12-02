//
//  MachineInspector.swift
//  Remote Control
//
//  Copyright © 2026 Advandz Technologies, LLC.
//

import SwiftUI
import UniformTypeIdentifiers

/// Which Keychain credential the credentials sheet edits: a machine's own, or the default for a kind.
struct CredentialTarget: Identifiable {
    var id: String { "\(machine?.id.uuidString ?? "default")-\(kind.rawValue)" }
    /// `nil` means the default credentials shared by machines without their own.
    var machine: Machine?
    var kind: KeychainService.Kind
}

// MARK: - Inspector

/// Inspector column: details for one machine, a summary for several, or a placeholder.
struct MachineInspector: View {
    @Environment(MachineStore.self) private var store
    @Environment(\.openWindow) private var openWindow
    var ids: Set<UUID>
    @Binding var credentialTarget: CredentialTarget?

    var body: some View {
        let ms = store.machines(Array(ids))
        if ms.count == 1, let m = ms.first {
            // Keyed on the machine so switching selection rebuilds the detail with fresh local state.
            MachineDetail(machine: m, credentialTarget: $credentialTarget)
                .id(m.id)
        } else if ms.count > 1 {
            MultiSelectionSummary(machines: ms)
        } else {
            ContentUnavailableView(
                "No Selection",
                systemImage: "cursorarrow.click",
                description: Text("Select one or more computers.")
            )
        }
    }
}

/// Inspector content for a multiple selection: counts, bulk actions and the list of machines.
struct MultiSelectionSummary: View {
    @Environment(MachineStore.self) private var store
    @Environment(\.openWindow) private var openWindow
    var machines: [Machine]

    var body: some View {
        let actions = MachineActions(store: store, openWindow: openWindow)
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("\(machines.count) Computers").font(.title2.bold())
                HStack(spacing: 14) {
                    stat("\(machines.filter(\.isOnline).count)", "Online")
                    stat("\(machines.filter(\.canScreenShare).count)", "Screen")
                    stat("\(machines.filter(\.canSSH).count)", "SSH")
                }
                GlassEffectContainer(spacing: 10) {
                    VStack(spacing: 10) {
                        HStack(spacing: 10) {
                            Button { actions.multiview(machines) } label: {
                                Label("Multiview", systemImage: "square.grid.2x2").frame(maxWidth: .infinity)
                            }
                            Button { actions.runCommand(machines) } label: {
                                Label("Command", systemImage: "terminal").frame(maxWidth: .infinity)
                            }
                        }
                        HStack(spacing: 10) {
                            Button { actions.files(machines) } label: {
                                Label("Copy Files", systemImage: "doc.on.doc").frame(maxWidth: .infinity)
                            }
                            Button { actions.wake(machines) } label: {
                                Label("Wake", systemImage: "sun.max").frame(maxWidth: .infinity)
                            }
                        }
                    }
                    .buttonStyle(.glass)
                    .controlSize(.large)
                }
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(machines) { m in
                        HStack {
                            StatusDot(online: m.isOnline)
                            OSIcon(os: m.os, size: 12)
                            Text(m.displayName)
                            Spacer()
                            Text(m.address)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                        .font(.callout)
                    }
                }
                .padding(14)
                .glassEffect(.regular, in: .rect(cornerRadius: 16))
            }
            .padding()
        }
    }

    /// A large number with a caption beneath it.
    func stat(_ v: String, _ l: LocalizedStringKey) -> some View {
        VStack {
            Text(v).font(.title.bold()).monospacedDigit()
            Text(l).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .glassEffect(.regular, in: .rect(cornerRadius: 14))
    }
}

// MARK: - Single machine

/// Editable details for one machine. Edits go to a local copy and are written back to the store on change.
struct MachineDetail: View {
    @Environment(MachineStore.self) private var store
    @Environment(\.openWindow) private var openWindow
    @State var machine: Machine
    @Binding var credentialTarget: CredentialTarget?
    // Cached Keychain lookups, refreshed when the credentials sheet closes.
    @State private var hasVNCCred = false
    @State private var hasSSHCred = false
    @State private var showKeyPicker = false

    init(machine: Machine, credentialTarget: Binding<CredentialTarget?>) {
        _machine = State(initialValue: machine)
        _credentialTarget = credentialTarget
    }

    var body: some View {
        let actions = MachineActions(store: store, openWindow: openWindow)
        Form {
            Section {
                VStack(spacing: 10) {
                    Image(systemName: machine.os.symbol)
                        .font(.system(size: 40, weight: .light))
                        .foregroundStyle(machine.os.tint)
                        .frame(width: 76, height: 76)
                        .glassEffect(.regular, in: .circle)
                    TextField("Name", text: $machine.name, prompt: Text(machine.hostname ?? machine.address))
                        .font(.title3.bold())
                        .multilineTextAlignment(.center)
                        .textFieldStyle(.plain)
                        .labelsHidden()
                    HStack(spacing: 6) {
                        StatusDot(online: machine.isOnline)
                        (machine.isOnline ? Text("Online") : Text("Last seen \(Machine.lastSeenText(machine.lastSeen))"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    ServiceBadges(services: machine.services)
                    GlassEffectContainer(spacing: 8) {
                        HStack(spacing: 8) {
                            Button { actions.control([machine]) } label: { Image(systemName: "cursorarrow.rays") }
                                .help("Control")
                                .disabled(!machine.canScreenShare)
                            Button { actions.observe([machine]) } label: { Image(systemName: "eye") }
                                .help("Observe")
                                .disabled(!machine.canScreenShare)
                            Button { actions.terminal([machine]) } label: { Image(systemName: "terminal") }
                                .help("Terminal")
                                .disabled(!machine.canSSH)
                            Button { actions.files([machine]) } label: { Image(systemName: "folder") }
                                .help("Files")
                                .disabled(!machine.canSSH)
                            Button { actions.wake([machine]) } label: { Image(systemName: "sun.max") }
                                .help("Wake")
                                .disabled(machine.macAddress == nil)
                        }
                        .buttonStyle(.glass)
                        .controlSize(.large)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
            }

            Section("Network") {
                LabeledContent("Address") {
                    TextField("", text: $machine.address).multilineTextAlignment(.trailing)
                }
                if let h = machine.hostname { LabeledContent("Hostname", value: h) }
                LabeledContent("MAC") {
                    TextField(
                        "",
                        text: Binding(get: { machine.macAddress ?? "" }, set: { machine.macAddress = $0.isEmpty ? nil : $0 }),
                        prompt: Text(verbatim: "aa:bb:cc:dd:ee:ff")
                    )
                    .multilineTextAlignment(.trailing)
                    .font(.system(.body, design: .monospaced))
                }
                Picker("System", selection: $machine.os) {
                    ForEach(RemoteOS.allCases) { Label($0.label, systemImage: $0.symbol).tag($0) }
                }
                if let b = machine.sshBanner { LabeledContent("SSH", value: b).font(.caption) }
                // RFB 003.889 is the version Apple's Screen Sharing server announces.
                if let r = machine.rfbVersion {
                    LabeledContent("RFB", value: r == "003.889" ? "Apple Screen Sharing" : r).font(.caption)
                }
            }

            Section("Connection") {
                // Empty text fields store nil so the Keychain or default value is used instead.
                LabeledContent("User") {
                    TextField(
                        "",
                        text: Binding(get: { machine.username ?? "" }, set: { machine.username = $0.isEmpty ? nil : $0 }),
                        prompt: Text("from Keychain")
                    )
                    .multilineTextAlignment(.trailing)
                }
                LabeledContent("VNC Port") {
                    TextField("", value: $machine.vncPort, format: .number.grouping(.never))
                        .multilineTextAlignment(.trailing)
                }
                LabeledContent("SSH Port") {
                    TextField("", value: $machine.sshPort, format: .number.grouping(.never))
                        .multilineTextAlignment(.trailing)
                }
                LabeledContent("SSH Key") {
                    HStack {
                        (machine.sshKeyPath.map { Text(verbatim: ($0 as NSString).lastPathComponent) } ?? Text("Default"))
                            .foregroundStyle(.secondary)
                        Button("Choose…") { showKeyPicker = true }
                        if machine.sshKeyPath != nil {
                            Button { machine.sshKeyPath = nil } label: { Image(systemName: "xmark.circle.fill") }
                                .buttonStyle(.plain)
                        }
                    }
                }
                // Unset means "decide by OS": PCs expect Control where a Mac user presses ⌘.
                Toggle(
                    "Send ⌘ as Control",
                    isOn: Binding(
                        get: { machine.commandAsControl ?? (machine.os != .macOS) },
                        set: { machine.commandAsControl = $0 }
                    )
                )
                TextField(
                    "Group",
                    text: Binding(get: { machine.group ?? "" }, set: { machine.group = $0.isEmpty ? nil : $0 })
                )
                Toggle("Saved", isOn: $machine.isSaved)
            }

            Section("Keychain") {
                credentialRow("Screen Sharing", has: hasVNCCred, kind: .screenSharing)
                credentialRow("SSH", has: hasSSHCred, kind: .ssh)
            }

            Section("Curtain Mode") {
                Label {
                    machine.curtainSupport.isAvailable
                        ? (machine.curtainSupport == .supported ? Text("Supported") : Text("Best effort"))
                        : Text("Not available")
                } icon: {
                    Image(systemName: machine.curtainSupport.isAvailable ? "checkmark.seal" : "nosign")
                }
                Text(machine.curtainSupport.reason).font(.caption).foregroundStyle(.secondary)
            }

            Section("Notes") {
                TextEditor(text: $machine.notes).frame(minHeight: 60)
            }
        }
        .formStyle(.grouped)
        .onChange(of: machine) { _, new in store.update(new) }
        // Pull in status found by background scans without overwriting fields the user is editing.
        .onChange(of: store.machine(machine.id)) { _, new in
            if let new,
               new.isOnline != machine.isOnline || new.services != machine.services || new.macAddress != machine.macAddress {
                machine.isOnline = new.isOnline
                machine.services = new.services
                machine.macAddress = new.macAddress
                machine.lastSeen = new.lastSeen
            }
        }
        // The target goes back to nil when the credentials sheet closes; re-check the Keychain then.
        .onChange(of: credentialTarget == nil) { refreshCreds() }
        .onAppear { refreshCreds() }
        .fileImporter(isPresented: $showKeyPicker, allowedContentTypes: [.data, .item]) { result in
            if case .success(let url) = result { machine.sshKeyPath = url.path }
        }
        // Start in ~/.ssh and show hidden files, since that's where keys live.
        .fileDialogDefaultDirectory(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh"))
        .fileDialogBrowserOptions(.includeHiddenFiles)
    }

    /// Re-reads whether this machine has its own Keychain credentials.
    func refreshCreds() {
        hasVNCCred = KeychainService.exists(kind: .screenSharing, account: machine.id.uuidString)
        hasSSHCred = KeychainService.exists(kind: .ssh, account: machine.id.uuidString)
    }

    /// Keychain status for one credential kind (stored, falling back to default, or none) with edit and delete.
    func credentialRow(_ title: LocalizedStringKey, has: Bool, kind: KeychainService.Kind) -> some View {
        HStack {
            Label(title, systemImage: has ? "key.fill" : "key")
            Spacer()
            (has
                ? Text("Stored")
                : (KeychainService.exists(kind: kind, account: KeychainService.defaultAccount) ? Text("Default") : Text("None")))
                .foregroundStyle(.secondary)
                .font(.caption)
            Button { credentialTarget = CredentialTarget(machine: machine, kind: kind) } label: {
                has ? Text("Edit…") : Text("Set…")
            }
            if has {
                Button(role: .destructive) {
                    KeychainService.delete(kind: kind, account: machine.id.uuidString)
                    refreshCreds()
                } label: { Image(systemName: "trash") }
                .buttonStyle(.borderless)
            }
        }
    }
}

// MARK: - Credentials sheet

/// Sheet for entering a user name and password and saving them to the Keychain.
struct CredentialsSheet: View {
    @Environment(\.dismiss) private var dismiss
    var target: CredentialTarget
    @State private var username = ""
    @State private var password = ""
    @State private var showPassword = false

    /// Sheet heading naming the credential kind and the machine (or "Default").
    var title: String {
        if target.kind == .ssh {
            return target.machine.map { String(localized: "SSH — \($0.displayName)") }
                ?? String(localized: "Default SSH Credentials")
        }
        return target.machine.map { String(localized: "Screen Sharing — \($0.displayName)") }
            ?? String(localized: "Default Screen Sharing Credentials")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: "key.horizontal.fill")
                    .font(.title2)
                    .frame(width: 44, height: 44)
                    .glassEffect(.regular.tint(.yellow.opacity(0.4)), in: .circle)
                VStack(alignment: .leading) {
                    Text(title).font(.headline)
                    Text("Stored securely in your login keychain.").font(.caption).foregroundStyle(.secondary)
                }
            }
            Form {
                TextField(
                    "User name",
                    text: $username,
                    prompt: target.kind == .screenSharing ? Text("Leave empty for VNC password only") : Text("user")
                )
                HStack {
                    if showPassword { TextField("Password", text: $password) } else { SecureField("Password", text: $password) }
                    Button { showPassword.toggle() } label: { Image(systemName: showPassword ? "eye.slash" : "eye") }
                        .buttonStyle(.borderless)
                }
            }
            .formStyle(.grouped)
            if target.kind == .screenSharing {
                Text("Macs: use a macOS account name and password (Apple Remote Desktop authentication). Other VNC servers: leave the user name empty and enter the VNC password.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save to Keychain") {
                    let account = target.machine?.id.uuidString ?? KeychainService.defaultAccount
                    let ok = KeychainService.save(
                        Credential(username: username, password: password),
                        kind: target.kind,
                        account: account,
                        label: target.machine?.displayName ?? "Default"
                    )
                    ToastCenter.shared.show(
                        ok ? String(localized: "Saved to Keychain") : String(localized: "Could not save to Keychain"),
                        symbol: "key",
                        error: !ok
                    )
                    dismiss()
                }
                .buttonStyle(.glassProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 440)
        .onAppear {
            let account = target.machine?.id.uuidString ?? KeychainService.defaultAccount
            if let c = KeychainService.load(kind: target.kind, account: account) {
                username = c.username
                password = c.password
            } else if let u = target.machine?.username {
                username = u
            }
        }
    }
}

// MARK: - Add computer sheet

/// Sheet for adding a computer by address, with optional service detection.
struct AddMachineSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(MachineStore.self) private var store
    @State private var name = ""
    @State private var address = ""
    @State private var os: RemoteOS = .unknown
    @State private var ssh = true
    @State private var vnc = true
    @State private var vncPort = 5900
    @State private var sshPort = 22
    @State private var mac = ""
    @State private var detecting = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Add Computer").font(.title2.bold())
            Form {
                TextField("Address", text: $address, prompt: Text("192.168.1.20 or host.local"))
                TextField("Name", text: $name, prompt: Text("Optional"))
                Picker("System", selection: $os) { ForEach(RemoteOS.allCases) { Text($0.label).tag($0) } }
                Toggle("Screen Sharing (VNC)", isOn: $vnc)
                if vnc { TextField("VNC Port", value: $vncPort, format: .number.grouping(.never)) }
                Toggle("SSH", isOn: $ssh)
                if ssh { TextField("SSH Port", value: $sshPort, format: .number.grouping(.never)) }
                TextField("MAC address", text: $mac, prompt: Text("For Wake-on-LAN (optional)"))
            }
            .formStyle(.grouped)
            HStack {
                Button {
                    detect()
                } label: {
                    if detecting {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("Detect", systemImage: "wand.and.stars")
                    }
                }
                .buttonStyle(.glass)
                .disabled(address.isEmpty || detecting)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Add") {
                    var m = Machine(name: name, address: address.trimmingCharacters(in: .whitespaces))
                    m.os = os
                    m.vncPort = vncPort
                    m.sshPort = sshPort
                    if vnc { m.services.insert(.vnc) }
                    if ssh { m.services.insert(.ssh) }
                    if !mac.isEmpty { m.macAddress = ARPTable.normalizeMAC(mac) }
                    store.add(m)
                    dismiss()
                }
                .buttonStyle(.glassProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(address.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 440)
    }

    /// Probes the address for open services and fills in OS, name, ports and MAC where they're still empty.
    func detect() {
        detecting = true
        let addr = address.trimmingCharacters(in: .whitespaces)
        Task {
            let ip = PortProbe.resolveIPv4(addr).map(NetworkInterfaceInfo.ipString) ?? addr
            // Include the ports typed in the form, in case the services run on non-standard ones.
            if let h = await NetworkScanner.scanHost(ip, ports: NetworkScanner.basePorts + [sshPort, vncPort], timeout: 2) {
                ssh = h.services.contains(.ssh)
                vnc = h.services.contains(.vnc) || h.services.contains(.ard)
                if os == .unknown { os = h.os }
                if name.isEmpty { name = h.hostname?.replacingOccurrences(of: ".local", with: "") ?? "" }
                if let p = h.vncPort { vncPort = p }
            } else {
                ToastCenter.shared.show(String(localized: "No services found at \(addr)"), error: true)
            }
            // The probe just talked to the host, so its MAC should now be in the ARP cache.
            if mac.isEmpty, let m = await ARPTable.read()[ip] { mac = m }
            detecting = false
        }
    }
}
