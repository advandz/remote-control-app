//
//  BatchCommandView.swift
//  Remote Control
//
//  Copyright © 2026 Advandz Technologies, LLC.
//

import SwiftUI

/// Window that runs a shell command, power action or curtain change over SSH on several machines
/// and shows each machine's result.
struct BatchCommandView: View {
    @Environment(MachineStore.self) private var store
    @Environment(AppSettings.self) private var settings
    var request: BatchRequest

    @State private var command = ""
    /// Optional cmd.exe alternative sent to Windows machines instead of `command`.
    @State private var windowsCommand = ""
    @State private var asRoot = false
    @State private var run: BatchRun?
    /// Result rows the user has expanded to show output.
    @State private var expanded = Set<UUID>()
    /// Recent commands, joined with U+0001, a separator that never appears in a typed command.
    @AppStorage("commandHistory") private var historyData = ""
    /// Guards `autostart` against running twice when the view reappears.
    @State private var started = false

    private var machines: [Machine] { store.machines(request.ids) }
    private var hasWindows: Bool { machines.contains { $0.os == .windows } }
    private var history: [String] { historyData.split(separator: "\u{1}").map(String.init) }

    // MARK: - Body

    var body: some View {
        VStack(spacing: 0) {
            switch request.mode {
            case .command: commandComposer
            case .power(let raw):
                actionHeader(
                    title: PowerAction(rawValue: raw)?.title ?? raw,
                    symbol: PowerAction(rawValue: raw)?.symbol ?? "power"
                )
            case .curtain(let on):
                actionHeader(
                    title: on ? String(localized: "Curtain On") : String(localized: "Curtain Off"),
                    symbol: "eye.slash"
                )
            }
            Divider()
            results
        }
        .navigationTitle(windowTitle)
        .navigationSubtitle(
            machines.count == 1 ? String(localized: "1 computer") : String(localized: "\(machines.count) computers")
        )
        .onAppear(perform: autostart)
    }

    private var windowTitle: String {
        switch request.mode {
        case .command: return String(localized: "Run UNIX Command")
        case .power(let raw): return PowerAction(rawValue: raw)?.title ?? String(localized: "Power")
        case .curtain(let on): return on ? String(localized: "Curtain On") : String(localized: "Curtain Off")
        }
    }

    // MARK: - Header

    /// Command entry area with templates, recent history, sudo toggle and Send.
    private var commandComposer: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Menu {
                    ForEach(CommandPreset.all) { p in
                        Button(p.title) {
                            command = p.unix
                            windowsCommand = p.windows
                        }
                    }
                    if !history.isEmpty {
                        Divider()
                        Section("Recent") {
                            ForEach(history.prefix(10), id: \.self) { h in Button(h.prefix(60)) { command = h } }
                        }
                    }
                } label: { Label("Templates", systemImage: "text.badge.star") }
                .fixedSize()
                Spacer()
                Toggle("Run as administrator (sudo)", isOn: $asRoot)
                    .help("Uses the stored SSH password for sudo on macOS and Linux")
            }
            (hasWindows ? Text("UNIX command (macOS / Linux)") : Text("UNIX command"))
                .font(.caption)
                .foregroundStyle(.secondary)
            editor($command, placeholder: "e.g. softwareupdate -l")
            if hasWindows {
                Text("Windows command (cmd.exe) — leave empty to send the UNIX command")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                editor($windowsCommand, placeholder: "e.g. ipconfig /all")
            }
            HStack {
                if let run, run.isRunning {
                    ProgressView(value: Double(run.completed), total: Double(max(1, run.results.count)))
                        .frame(width: 160)
                    Button("Stop") { run.cancel() }.buttonStyle(.glass)
                }
                Spacer()
                Button {
                    send()
                } label: {
                    Label("Send", systemImage: "paperplane.fill")
                }
                .buttonStyle(.glassProminent)
                .controlSize(.large)
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || run?.isRunning == true)
            }
        }
        .padding(18)
    }

    /// Monospaced multi-line editor with a placeholder (`TextEditor` has none of its own).
    private func editor(_ text: Binding<String>, placeholder: LocalizedStringKey) -> some View {
        TextEditor(text: text)
            .font(.system(.body, design: .monospaced))
            .scrollContentBackground(.hidden)
            .frame(minHeight: 64, maxHeight: 120)
            .padding(8)
            .overlay(alignment: .topLeading) {
                if text.wrappedValue.isEmpty {
                    // Padding lines the placeholder up with the editor's own text inset.
                    Text(placeholder)
                        .font(.system(.body, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .padding(13)
                        .allowsHitTesting(false)
                }
            }
            .glassEffect(.regular, in: .rect(cornerRadius: 12))
    }

    /// Header for power and curtain runs, which start immediately and have nothing to edit.
    private func actionHeader(title: String, symbol: String) -> some View {
        HStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.title2)
                .frame(width: 46, height: 46)
                .glassEffect(.regular, in: .circle)
            VStack(alignment: .leading) {
                Text(title).font(.title3.bold())
                if let run {
                    Text("\(run.succeeded) succeeded · \(run.completed) of \(run.results.count) finished")
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            if run?.isRunning == true { ProgressView().controlSize(.small) }
        }
        .padding(18)
    }

    // MARK: - Results

    /// One row per machine; placeholders are shown until a run starts.
    private var results: some View {
        ScrollView {
            LazyVStack(spacing: 10) {
                ForEach(run?.results ?? machines.map { BatchRun.HostResult(machine: $0) }) { r in
                    // Small runs show every output expanded; larger ones start collapsed.
                    ResultRow(
                        result: r,
                        expanded: Binding(
                            get: { expanded.contains(r.id) || machines.count <= 4 },
                            set: { if $0 { expanded.insert(r.id) } else { expanded.remove(r.id) } }
                        )
                    )
                }
            }
            .padding(16)
        }
    }

    // MARK: - Running

    /// Power and curtain requests run as soon as the window opens; commands wait for Send.
    private func autostart() {
        guard !started else { return }
        started = true
        switch request.mode {
        case .command: break
        case .power(let raw):
            guard let action = PowerAction(rawValue: raw) else { return }
            let r = BatchRun(title: action.title, machines: machines)
            run = r
            r.start(asRoot: action.needsRoot, timeout: 30, concurrency: settings.batchConcurrency) {
                action.command(for: $0.os)
            }
        case .curtain(let on):
            let r = BatchRun(title: "Curtain", machines: machines)
            run = r
            r.startCustom { m, output in
                guard m.curtainSupport.isAvailable else { throw FileTransferError.failed(m.curtainSupport.reason) }
                let res = await CurtainService.set(on, machine: m)
                output(res.combined)
                if res.exitCode != 0 {
                    throw FileTransferError.failed(String(localized: "Exit code \(Int(res.exitCode))"))
                }
            }
        }
    }

    /// Records the command in history and runs it on every machine.
    private func send() {
        let unix = command.trimmingCharacters(in: .whitespacesAndNewlines)
        let win = windowsCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        // Move the command to the front of the history, keeping the newest 25.
        var h = history.filter { $0 != unix }
        h.insert(unix, at: 0)
        historyData = h.prefix(25).joined(separator: "\u{1}")
        let r = BatchRun(title: "Command", machines: machines)
        run = r
        r.start(asRoot: asRoot, timeout: settings.batchTimeout, concurrency: settings.batchConcurrency) { m in
            m.os == .windows && !win.isEmpty ? win : unix
        }
    }
}

/// One machine's status in a batch run, expandable to show its output.
struct ResultRow: View {
    var result: BatchRun.HostResult
    @Binding var expanded: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { expanded.toggle() } label: {
                HStack(spacing: 10) {
                    statusIcon
                    OSIcon(os: result.machine.os, size: 12)
                    Text(result.machine.displayName).fontWeight(.semibold)
                    Text(result.machine.address).foregroundStyle(.secondary).monospacedDigit()
                    Spacer()
                    Text(statusText).font(.caption).foregroundStyle(.secondary)
                    if let d = result.duration {
                        Text(String(format: "%.1fs", d))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.tertiary)
                    }
                    Image(systemName: "chevron.right")
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                        .foregroundStyle(.secondary)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            if expanded && !result.output.isEmpty {
                ScrollView(.horizontal) {
                    Text(result.output.trimmingCharacters(in: .newlines))
                        .font(.system(size: 11.5, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 260)
                .padding(10)
                .background(.black.opacity(0.06), in: .rect(cornerRadius: 8))
            }
        }
        .padding(12)
        .glassEffect(.regular.tint(tint.opacity(0.12)), in: .rect(cornerRadius: 14))
    }

    private var tint: Color {
        switch result.status {
        case .success: return .green
        case .failed: return .red
        case .running: return .blue
        default: return .clear
        }
    }

    @ViewBuilder private var statusIcon: some View {
        switch result.status {
        case .pending: Image(systemName: "circle.dotted").foregroundStyle(.secondary)
        case .running: ProgressView().controlSize(.small)
        case .success: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed: Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
        case .cancelled: Image(systemName: "minus.circle").foregroundStyle(.secondary)
        }
    }

    private var statusText: String {
        switch result.status {
        case .pending: return String(localized: "Waiting")
        case .running: return String(localized: "Running…")
        case .success: return String(localized: "Done")
        case .failed(let m): return m
        case .cancelled: return String(localized: "Cancelled")
        }
    }
}
