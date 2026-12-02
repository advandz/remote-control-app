//
//  SettingsView.swift
//  Remote Control
//
//  Copyright © 2026 Advandz Technologies, LLC.
//

import SwiftUI

/// App settings, presented as a sheet on the main window (⌘,). The pane switcher mimics the
/// icon toolbar of a macOS Settings window.
struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var pane: Pane = .scanning

    /// The settings panes, in toolbar order.
    enum Pane: CaseIterable, Identifiable {
        case scanning, screen, ssh, credentials
        var id: Self { self }
        var symbol: String {
            switch self {
            case .scanning: "dot.radiowaves.left.and.right"
            case .screen: "display"
            case .ssh: "terminal"
            case .credentials: "key"
            }
        }
        var title: LocalizedStringKey {
            switch self {
            case .scanning: "Scanning"
            case .screen: "Screen Sharing"
            case .ssh: "SSH"
            case .credentials: "Credentials"
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                ForEach(Pane.allCases) { p in
                    Button { pane = p } label: {
                        VStack(spacing: 3) {
                            Image(systemName: p.symbol)
                                .font(.system(size: 20))
                                .frame(height: 24)
                            Text(p.title).font(.caption)
                        }
                        .frame(minWidth: 72)
                        .padding(.vertical, 6)
                        .padding(.horizontal, 4)
                        .foregroundStyle(pane == p ? Color.accentColor : Color.secondary)
                        .background(pane == p ? Color.primary.opacity(0.08) : .clear,
                                    in: RoundedRectangle(cornerRadius: 8))
                        .contentShape(Rectangle())
                    }
                    // Plain buttons with our own selection highlight, without a focus ring, to look like
                    // the native Settings toolbar.
                    .buttonStyle(.plain)
                    .focusEffectDisabled()
                    .accessibilityAddTraits(pane == p ? .isSelected : [])
                }
            }
            .padding(.top, 14)
            .padding(.bottom, 8)
            Divider()
            Group {
                switch pane {
                case .scanning: ScanSettings()
                case .screen: ScreenSettings()
                case .ssh: SSHSettings()
                case .credentials: DefaultCredentialSettings()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .buttonStyle(.glassProminent)
                    .keyboardShortcut(.defaultAction)
            }
            .padding()
        }
        .frame(width: 580, height: 480)
    }
}

// MARK: - Panes

/// Network scan options: address ranges, extra ports, timeouts and the detected interfaces.
private struct ScanSettings: View {
    @Environment(AppSettings.self) private var s
    var body: some View {
        @Bindable var s = s
        Form {
            Section {
                TextField(
                    "Custom ranges",
                    text: $s.customRanges,
                    prompt: Text("e.g. 192.168.1.0/24, 10.0.0.10-10.0.0.60")
                )
                Text("Leave empty to scan the subnets of all active interfaces (limited to /22).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("Additional ports", text: $s.extraPorts, prompt: Text("e.g. 2222, 5902"))
            }
            Section {
                LabeledContent("Probe timeout") {
                    Slider(value: $s.scanTimeout, in: 0.2...3, step: 0.1) { Text("") }
                    Text("\(String(format: "%.1f", s.scanTimeout))s").monospacedDigit().frame(width: 40)
                }
                Stepper("Parallel hosts: \(s.scanConcurrency)", value: $s.scanConcurrency, in: 8...256, step: 8)
                Toggle("Use Bonjour discovery", isOn: $s.useBonjour)
            }
            Section {
                let ifaces = NetworkInterfaceInfo.current()
                ForEach(ifaces, id: \.self) { i in
                    LabeledContent(i.name, value: "\(NetworkInterfaceInfo.ipString(i.address))/\(i.prefix)")
                }
            } header: { Text("Interfaces") }
        }
        .formStyle(.grouped)
    }
}

/// Screen Sharing (VNC) options: encoding, clipboard, keyboard handling and multiview refresh rate.
private struct ScreenSettings: View {
    @Environment(AppSettings.self) private var s
    var body: some View {
        @Bindable var s = s
        Form {
            Toggle("Prefer ZRLE compression", isOn: $s.preferZRLE)
            Toggle("Copy remote clipboard to this Mac", isOn: $s.syncClipboard)
            Toggle("Send keyboard shortcuts (⌘Q, ⌘Tab…) to remote", isOn: $s.captureShortcuts)
            Toggle("Send ⌘ as Control on Windows and Linux", isOn: $s.commandAsControlForPC)
            LabeledContent("Multiview refresh") {
                Slider(value: $s.observeInterval, in: 0...5, step: 0.25) { Text("") }
                (s.observeInterval == 0 ? Text("Live") : Text("\(String(format: "%.2f", s.observeInterval))s"))
                    .monospacedDigit()
                    .frame(width: 50)
            }
        }
        .formStyle(.grouped)
    }
}

/// SSH options: host key policy, batch command timeout and concurrency.
private struct SSHSettings: View {
    @Environment(AppSettings.self) private var s
    var body: some View {
        @Bindable var s = s
        Form {
            Toggle("Strict host key checking", isOn: $s.sshStrictHostKeys)
            Text("When off, new host keys are accepted on first connect (changed keys are always rejected).")
                .font(.caption)
                .foregroundStyle(.secondary)
            LabeledContent("Command timeout") {
                Slider(value: $s.batchTimeout, in: 10...900, step: 10) { Text("") }
                Text("\(Int(s.batchTimeout))s").monospacedDigit().frame(width: 50)
            }
            Stepper("Parallel connections: \(s.batchConcurrency)", value: $s.batchConcurrency, in: 1...64)
            Text("Uses the system OpenSSH client (/usr/bin/ssh), your ~/.ssh/config, keys and ssh-agent. Passwords are supplied from the Keychain through an askpass helper and never appear in process arguments.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
    }
}

/// Fallback Keychain credentials used for machines that have none of their own.
private struct DefaultCredentialSettings: View {
    @State private var target: CredentialTarget?
    /// Bumped after a change so the form re-reads the Keychain (it isn't observable).
    @State private var refresh = 0
    var body: some View {
        Form {
            Section {
                row("Screen Sharing", kind: .screenSharing)
                row("SSH", kind: .ssh)
            } footer: {
                Text("Default credentials are used for any computer without its own Keychain entry — handy for fleets that share an admin account.")
            }
        }
        .formStyle(.grouped)
        .id(refresh)
        .sheet(item: $target, onDismiss: { refresh += 1 }) { CredentialsSheet(target: $0) }
    }

    /// One credential kind with Set/Edit and Remove buttons.
    func row(_ title: LocalizedStringKey, kind: KeychainService.Kind) -> some View {
        let has = KeychainService.exists(kind: kind, account: KeychainService.defaultAccount)
        return HStack {
            Label(title, systemImage: has ? "key.fill" : "key")
            Spacer()
            Button { target = CredentialTarget(machine: nil, kind: kind) } label: {
                has ? Text("Edit…") : Text("Set…")
            }
            if has {
                Button("Remove", role: .destructive) {
                    KeychainService.delete(kind: kind, account: KeychainService.defaultAccount)
                    refresh += 1
                }
            }
        }
    }
}
