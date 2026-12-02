//
//  MultiviewWindow.swift
//  Remote Control
//
//  Copyright © 2026 Advandz Technologies, LLC.
//

import SwiftUI

/// Grid of live, view-only screen thumbnails for several machines at once.
struct MultiviewWindow: View {
    @Environment(MachineStore.self) private var store
    @Environment(AppSettings.self) private var settings
    @Environment(\.openWindow) private var openWindow
    /// Machines to show, in order.
    var ids: [UUID]
    @State private var sessions: [VNCSession] = []
    @State private var tileWidth: Double = 380
    /// The tile last clicked; the toolbar's Control button acts on it.
    @State private var focused: UUID?

    var body: some View {
        ScrollView {
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: tileWidth, maximum: tileWidth * 1.6), spacing: 16)],
                spacing: 16
            ) {
                ForEach(sessions) { s in
                    MultiviewTile(session: s, isFocused: focused == s.machine.id)
                        // The double-tap handler must come first, or the single tap swallows it.
                        .onTapGesture(count: 2) {
                            openWindow(id: "screen", value: ScreenRequest(machineID: s.machine.id, observe: false))
                        }
                        .onTapGesture { focused = s.machine.id }
                        .contextMenu {
                            Button("Control") {
                                openWindow(id: "screen", value: ScreenRequest(machineID: s.machine.id, observe: false))
                            }
                            Button("Observe Full Size") {
                                openWindow(id: "screen", value: ScreenRequest(machineID: s.machine.id, observe: true))
                            }
                            Button("Open Terminal") { openWindow(id: "terminal", value: s.machine.id) }
                                .disabled(!s.machine.canSSH)
                            Divider()
                            Button("Reconnect") { s.connect() }
                        }
                }
            }
            .padding(20)
        }
        .background(.background.secondary)
        .navigationTitle("Multiview")
        .navigationSubtitle("\(sessions.filter { $0.state == .connected }.count) of \(sessions.count) connected")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                HStack {
                    Image(systemName: "square.grid.3x3").foregroundStyle(.secondary)
                    Slider(value: $tileWidth, in: 220...900).frame(width: 140)
                    Image(systemName: "square.grid.2x2").foregroundStyle(.secondary)
                }
                .padding(.horizontal, 8)
                .help("Tile size")
            }
            ToolbarSpacer(.fixed)
            ToolbarItemGroup(placement: .primaryAction) {
                Button { sessions.forEach { $0.connect() } } label: {
                    Label("Reconnect All", systemImage: "arrow.clockwise")
                }
                Button {
                    if let f = focused { openWindow(id: "screen", value: ScreenRequest(machineID: f, observe: false)) }
                } label: { Label("Control", systemImage: "cursorarrow.rays") }
                .disabled(focused == nil)
                Button {
                    openWindow(id: "batch", value: BatchRequest(ids: sessions.map(\.machine.id), mode: .command))
                } label: { Label("Run Command", systemImage: "terminal") }
            }
        }
        .onAppear {
            // Observe mode with the slower update interval keeps many simultaneous streams cheap.
            sessions = store.machines(ids).map {
                VNCSession(machine: $0, observeMode: true, updateInterval: settings.observeInterval)
            }
            sessions.forEach { $0.connect() }
        }
        .onDisappear { sessions.forEach { $0.disconnect() } }
    }
}

/// One machine's thumbnail in the multiview grid, with its name and connection state overlaid.
struct MultiviewTile: View {
    var session: VNCSession
    var isFocused: Bool

    var body: some View {
        let size = session.framebufferSize
        // Use a typical 16:10 placeholder until the first framebuffer arrives.
        let aspect = size.width > 0 ? size.width / size.height : 16.0 / 10.0
        ZStack(alignment: .bottomLeading) {
            VNCDisplay(session: session, inputEnabled: false)
                .aspectRatio(aspect, contentMode: .fit)
                .clipShape(.rect(cornerRadius: 14))
                .overlay {
                    switch session.state {
                    case .connecting(let s): VStack { ProgressView(); Text(s).font(.caption) }
                    case .needsCredentials:
                        Label("Credentials needed — double-click", systemImage: "key")
                            .font(.caption)
                            .padding(8)
                            .glassEffect(.regular, in: .capsule)
                    case .failed(let m):
                        Text(m)
                            .font(.caption)
                            .multilineTextAlignment(.center)
                            .padding(10)
                            .glassEffect(.regular, in: .rect(cornerRadius: 10))
                            .padding()
                    case .disconnected: Label("Disconnected", systemImage: "bolt.horizontal").font(.caption)
                    default: EmptyView()
                    }
                }
            HStack(spacing: 6) {
                StatusDot(online: session.state == .connected)
                OSIcon(os: session.machine.os, size: 11)
                Text(session.machine.displayName).font(.callout.weight(.semibold)).lineLimit(1)
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .glassEffect(.regular, in: .capsule)
            .padding(10)
        }
        .padding(4)
        .overlay(RoundedRectangle(cornerRadius: 17).stroke(isFocused ? Color.accentColor : .clear, lineWidth: 3))
        .contentShape(.rect)
    }
}
