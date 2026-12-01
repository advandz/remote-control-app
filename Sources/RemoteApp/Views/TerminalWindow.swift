//
//  TerminalWindow.swift
//  Remote Control
//
//  Copyright © 2026 Advandz Technologies, LLC.
//

import SwiftUI
import SwiftTerm

@MainActor
@Observable
final class TerminalSessionModel {
    var title: String
    var running = false
    var exitCode: Int32?
    var generation = 0
    init(title: String) { self.title = title }
}

struct TerminalWindow: View {
    var machine: Machine
    @State private var model: TerminalSessionModel

    init(machine: Machine) {
        self.machine = machine
        _model = State(initialValue: TerminalSessionModel(title: machine.displayName))
    }

    var body: some View {
        ZStack {
            SSHTerminalView(machine: machine, model: model)
                .id(model.generation)
                .padding(6)
            if !model.running, model.exitCode != nil {
                VStack(spacing: 12) {
                    Image(systemName: "bolt.horizontal.circle").font(.system(size: 30))
                    Group {
                        if let code = model.exitCode, code != 0 {
                            Text("Session ended (exit \(Int(code)))")
                        } else {
                            Text("Session ended")
                        }
                    }
                    .font(.headline)
                    Button("Reconnect") { model.exitCode = nil; model.generation += 1 }
                        .buttonStyle(.glassProminent)
                }
                .padding(26)
                .glassEffect(.regular, in: .rect(cornerRadius: 22))
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
        .navigationTitle(model.title)
        .navigationSubtitle(Text(verbatim: "ssh \(SSHService.target(for: machine).destination)"))
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { model.exitCode = nil; model.generation += 1 } label: { Label("Reconnect", systemImage: "arrow.clockwise") }
            }
        }
    }
}

struct SSHTerminalView: NSViewRepresentable {
    var machine: Machine
    var model: TerminalSessionModel

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    func makeNSView(context: Context) -> LocalProcessTerminalView {
        let tv = LocalProcessTerminalView(frame: NSRect(x: 0, y: 0, width: 800, height: 500))
        tv.processDelegate = context.coordinator
        tv.font = NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular)
        tv.nativeBackgroundColor = .textBackgroundColor
        tv.nativeForegroundColor = .textColor
        let t = SSHService.target(for: machine)
        let args = SSHService.interactiveArgs(t)
        tv.startProcess(executable: SSHService.sshPath, args: args, environment: SSHService.environmentArray(t), execName: "ssh")
        model.running = true
        DispatchQueue.main.async { tv.window?.makeFirstResponder(tv) }
        return tv
    }

    func updateNSView(_ nsView: LocalProcessTerminalView, context: Context) {}

    static func dismantleNSView(_ nsView: LocalProcessTerminalView, coordinator: Coordinator) {
        nsView.terminate()
    }

    final class Coordinator: NSObject, LocalProcessTerminalViewDelegate {
        let model: TerminalSessionModel
        init(model: TerminalSessionModel) { self.model = model }

        func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}
        func setTerminalTitle(source: LocalProcessTerminalView, title: String) {
            Task { @MainActor in if !title.isEmpty { self.model.title = title } }
        }
        func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
        func processTerminated(source: TerminalView, exitCode: Int32?) {
            Task { @MainActor in
                self.model.running = false
                self.model.exitCode = exitCode ?? -1
            }
        }
    }
}
