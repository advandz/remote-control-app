//
//  ScreenSharingWindow.swift
//  Remote Control
//
//  Copyright © 2026 Advandz Technologies, LLC.
//

import SwiftUI
import UniformTypeIdentifiers

/// Window showing one machine's screen over VNC, in observe (view-only) or control mode.
struct ScreenSharingWindow: View {
    @Environment(MachineStore.self) private var store
    @Environment(AppSettings.self) private var settings
    @Environment(\.openWindow) private var openWindow
    @State private var session: VNCSession
    @State private var controlling: Bool
    /// Whether this window turned on curtain mode (the remote screen is hidden from local users).
    @State private var curtainOn = false
    @State private var curtainBusy = false

    // Credential form fields, shown when the server asks for a password.
    @State private var username = ""
    @State private var password = ""
    @State private var remember = true

    @State private var showTypeText = false
    @State private var textToType = ""

    init(machine: Machine, startObserving: Bool) {
        _session = State(initialValue: VNCSession(machine: machine, observeMode: startObserving))
        _controlling = State(initialValue: !startObserving)
    }

    // MARK: - Body

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VNCDisplay(
                session: session,
                inputEnabled: controlling && session.state == .connected,
                captureShortcuts: settings.captureShortcuts
            )
            .ignoresSafeArea()
            // Keep the display in the hierarchy but hidden until the first frame, so the overlay shows on black.
            .opacity(session.hasFrame ? 1 : 0)
            overlay
        }
        .navigationTitle(session.machine.displayName)
        .navigationSubtitle(subtitle)
        .toolbar { toolbar }
        .onAppear {
            username = KeychainService.resolve(kind: .screenSharing, machine: session.machine)?.username
                ?? session.machine.username
                ?? ""
            session.connect()
        }
        .onDisappear {
            // Never leave a remote screen curtained after the window that controls it has closed.
            if curtainOn { Task { _ = await CurtainService.set(false, machine: session.machine) } }
            session.disconnect()
        }
        .onChange(of: controlling) { _, c in session.observeMode = !c }
        .sheet(isPresented: $showTypeText) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Type Text on Remote").font(.headline)
                TextEditor(text: $textToType)
                    .font(.body.monospaced())
                    .frame(minHeight: 120)
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .glassEffect(.regular, in: .rect(cornerRadius: 10))
                HStack {
                    Spacer()
                    Button("Cancel") { showTypeText = false }
                    Button("Type") {
                        session.type(text: textToType)
                        showTypeText = false
                    }
                    .buttonStyle(.glassProminent)
                }
            }
            .padding(20)
            .frame(width: 420)
        }
    }

    /// Window subtitle: connection state, or mode and remote resolution once connected.
    private var subtitle: String {
        switch session.state {
        case .connected:
            let s = session.framebufferSize
            let mode = controlling ? String(localized: "Controlling") : String(localized: "Observing")
            return curtainOn
                ? String(localized: "\(mode) · \(Int(s.width))×\(Int(s.height)) · Curtain")
                : String(localized: "\(mode) · \(Int(s.width))×\(Int(s.height))")
        case .connecting(let s): return s
        case .needsCredentials: return String(localized: "Authentication required")
        case .failed: return String(localized: "Disconnected")
        case .disconnected: return String(localized: "Disconnected")
        case .idle: return ""
        }
    }

    // MARK: - Overlays

    /// Centered card for every state other than a live screen (connecting, credentials, errors).
    @ViewBuilder private var overlay: some View {
        switch session.state {
        case .connecting(let s):
            VStack(spacing: 12) {
                ProgressView().controlSize(.large)
                Text(s).font(.headline)
                Text(verbatim: "\(session.machine.address):\(session.machine.vncPort)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(28)
            .glassEffect(.regular, in: .rect(cornerRadius: 24))
        case .needsCredentials(let needsUser, let message):
            credentialForm(needsUser: needsUser, message: message)
        case .failed(let msg):
            statusCard(icon: "exclamationmark.triangle.fill", title: "Couldn't connect", message: msg, tint: .orange)
        case .disconnected:
            statusCard(
                icon: "bolt.horizontal.circle",
                title: "Disconnected",
                message: String(localized: "The remote computer closed the connection."),
                tint: .secondary
            )
        case .connected where !session.hasFrame:
            ProgressView("Waiting for screen…").padding(24).glassEffect(.regular, in: .rect(cornerRadius: 20))
        default:
            EmptyView()
        }
    }

    /// Error or disconnect card with Reconnect and, when SSH is available, Open Terminal.
    private func statusCard(icon: String, title: LocalizedStringKey, message: String, tint: Color) -> some View {
        VStack(spacing: 14) {
            Image(systemName: icon).font(.system(size: 36)).foregroundStyle(tint)
            Text(title).font(.title3.bold())
            Text(message).multilineTextAlignment(.center).foregroundStyle(.secondary).frame(maxWidth: 380)
            HStack {
                Button("Reconnect") { session.connect() }.buttonStyle(.glassProminent)
                if session.machine.canSSH {
                    Button("Open Terminal") { openWindow(id: "terminal", value: session.machine.id) }.buttonStyle(.glass)
                }
            }
        }
        .padding(28)
        .glassEffect(.regular, in: .rect(cornerRadius: 26))
    }

    /// Password (and optionally user name) prompt shown when the VNC server requires authentication.
    private func credentialForm(needsUser: Bool, message: String?) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: session.machine.os.symbol)
                    .font(.title)
                    .frame(width: 50, height: 50)
                    .glassEffect(.regular, in: .circle)
                VStack(alignment: .leading) {
                    Text("Connect to “\(session.machine.displayName)”").font(.headline)
                    (needsUser
                        ? Text("Enter a user name and password for this computer.")
                        : Text("Enter the VNC password for this computer."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if let message {
                Label(message, systemImage: "exclamationmark.circle")
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            if needsUser {
                TextField("User name", text: $username).textFieldStyle(.roundedBorder)
            }
            SecureField("Password", text: $password).textFieldStyle(.roundedBorder)
                .onSubmit(submit)
            Toggle("Remember in Keychain", isOn: $remember)
            HStack {
                Spacer()
                Button("Connect", action: submit)
                    .buttonStyle(.glassProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 380)
        .glassEffect(.regular, in: .rect(cornerRadius: 26))
    }

    /// Optionally saves the entered credential to the Keychain, then reconnects with it.
    private func submit() {
        let cred = Credential(username: username, password: password)
        if remember {
            KeychainService.save(
                cred,
                kind: .screenSharing,
                account: session.machine.id.uuidString,
                label: session.machine.displayName
            )
        }
        session.connect(credential: cred)
        // Don't keep the password in view state longer than needed.
        password = ""
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            Picker("Mode", selection: $controlling) {
                Label("Observe", systemImage: "eye").tag(false)
                Label("Control", systemImage: "cursorarrow.rays").tag(true)
            }
            .pickerStyle(.segmented)
            .help("Switch between view-only and control mode")
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                toggleCurtain()
            } label: {
                if curtainOn {
                    Label("Curtain On", systemImage: "eye.slash.fill")
                } else {
                    Label("Curtain", systemImage: "eye.slash")
                }
            }
            .disabled(!session.machine.curtainSupport.isAvailable || curtainBusy)
            .help(session.machine.curtainSupport.reason)

            Menu {
                Button("Send Clipboard to Remote") { session.sendClipboard() }
                Button("Type Text…") { showTypeText = true }
                if let clip = session.lastClipboard {
                    Button("Copy Remote Clipboard") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(clip, forType: .string)
                    }
                }
            } label: { Label("Clipboard", systemImage: "doc.on.clipboard") }
            .disabled(session.state != .connected)

            Menu {
                Button("Ctrl-Alt-Delete") { session.sendCtrlAltDel() }
                Toggle(
                    "Send ⌘ as Control",
                    isOn: Binding(get: { session.commandAsControl }, set: { session.commandAsControl = $0 })
                )
                Toggle(
                    "Capture Keyboard Shortcuts",
                    isOn: Binding(get: { settings.captureShortcuts }, set: { settings.captureShortcuts = $0 })
                )
            } label: { Label("Keys", systemImage: "keyboard") }
            .disabled(session.state != .connected)
        }
        ToolbarSpacer(.fixed)
        ToolbarItemGroup(placement: .primaryAction) {
            Button { session.refresh() } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                .disabled(session.state != .connected)
            Button { saveScreenshot() } label: { Label("Screenshot", systemImage: "camera") }
                .disabled(!session.hasFrame)
            Button { openWindow(id: "files", value: [session.machine.id]) } label: {
                Label("Files", systemImage: "folder")
            }
                .disabled(!session.machine.canSSH)
        }
    }

    // MARK: - Actions

    /// Turns curtain mode on or off over SSH and reports the outcome.
    private func toggleCurtain() {
        curtainBusy = true
        let target = !curtainOn
        Task {
            let r = await CurtainService.set(target, machine: session.machine)
            curtainBusy = false
            if r.exitCode == 0 {
                curtainOn = target
                ToastCenter.shared.show(
                    target ? String(localized: "Curtain enabled") : String(localized: "Curtain disabled"),
                    symbol: "eye.slash"
                )
            } else {
                let msg = r.combined.trimmingCharacters(in: .whitespacesAndNewlines)
                let alert = NSAlert()
                alert.messageText = String(localized: "Curtain mode failed")
                alert.informativeText = msg.isEmpty ? String(localized: "Exit code \(Int(r.exitCode))") : msg
                alert.runModal()
            }
        }
    }

    /// Saves the current remote frame as a PNG named after the machine and a timestamp.
    private func saveScreenshot() {
        guard let img = session.snapshot() else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        // Colons are swapped out because Finder shows them as slashes in file names.
        panel.nameFieldStringValue = "\(session.machine.displayName) \(Date().formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false)).replacingOccurrences(of: ":", with: "-")).png"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let rep = NSBitmapImageRep(cgImage: img)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }
}
