//
//  VNCSession.swift
//  Remote Control
//
//  Copyright © 2026 Advandz Technologies, LLC.
//

import AppKit
import Observation

/// Main-actor façade over an RFBConnection, consumed by SwiftUI.
@MainActor
@Observable
final class VNCSession: Identifiable {
    enum State: Equatable {
        case idle, connecting(String), connected, needsCredentials(needsUsername: Bool, message: String?), failed(String), disconnected
    }

    let id = UUID()
    var machine: Machine
    var state: State = .idle
    var desktopName = ""
    var framebufferSize: CGSize = .zero
    var observeMode: Bool
    var hasFrame = false
    var commandAsControl = false
    var lastClipboard: String?

    @ObservationIgnored private(set) var connection: RFBConnection?
    @ObservationIgnored private weak var view: VNCDisplayView?
    @ObservationIgnored private var lastImage: CGImage?
    @ObservationIgnored var updateInterval: TimeInterval = 0

    init(machine: Machine, observeMode: Bool, updateInterval: TimeInterval = 0) {
        self.machine = machine
        self.observeMode = observeMode
        self.updateInterval = updateInterval
        self.commandAsControl = machine.commandAsControl ?? (machine.os != .macOS && AppSettings.shared.commandAsControlForPC)
    }

    func attach(view: VNCDisplayView) {
        self.view = view
        if let lastImage { view.display(image: lastImage) }
    }

    func connect(credential: Credential? = nil) {
        disconnect()
        let cred = credential ?? KeychainService.resolve(kind: .screenSharing, machine: machine)
        var opts = RFBConnection.Options(host: machine.address, port: machine.vncPort)
        opts.username = cred?.username.isEmpty == false ? cred?.username : nil
        opts.password = cred?.password
        opts.minUpdateInterval = updateInterval
        opts.preferZRLE = AppSettings.shared.preferZRLE
        let conn = RFBConnection(options: opts)
        conn.onEvent = { [weak self] e in
            MainActor.assumeIsolated { self?.handle(e, connection: conn) }
        }
        connection = conn
        state = .connecting(String(localized: "Connecting…"))
        conn.start()
    }

    func disconnect() {
        connection?.onEvent = nil
        connection?.stop()
        connection = nil
        if case .connected = state { state = .disconnected }
    }

    private func handle(_ e: RFBConnection.Event, connection conn: RFBConnection) {
        guard conn === connection else { return }
        switch e {
        case .status(let s):
            state = .connecting(s)
        case .connected(let name, let w, let h, let apple):
            desktopName = name
            framebufferSize = CGSize(width: w, height: h)
            state = .connected
            if apple, machine.rfbVersion != "003.889" {
                machine.rfbVersion = "003.889"
                machine.services.insert(.ard)
                if machine.os == .unknown { machine.os = .macOS }
                MachineStore.shared.update(machine)
            }
        case .resized(let w, let h):
            framebufferSize = CGSize(width: w, height: h)
        case .frame(let image):
            lastImage = image
            view?.display(image: image)
            if !hasFrame { hasFrame = true }
        case .clipboard(let text):
            lastClipboard = text
            if AppSettings.shared.syncClipboard && !observeMode {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            }
        case .bell:
            if !observeMode { NSSound.beep() }
        case .closed(let error):
            connection = nil
            if let error = error as? RFBError {
                switch error {
                case .credentialsRequired(let u):
                    state = .needsCredentials(needsUsername: u, message: nil)
                case .authenticationFailed(let m):
                    state = .needsCredentials(needsUsername: machine.isAppleScreenSharing, message: m)
                default:
                    state = .failed(error.localizedDescription)
                }
            } else if let error {
                state = .failed(error.localizedDescription)
            } else {
                state = .disconnected
            }
        }
    }

    func sendClipboard() {
        guard let s = NSPasteboard.general.string(forType: .string) else { return }
        connection?.sendClipboard(s)
    }

    /// Types text by sending key events (works even where clipboard sync isn't supported).
    func type(text: String) {
        guard let c = connection else { return }
        for scalar in text.unicodeScalars {
            let sym = scalar == "\n" ? 0xff0d : KeySymMap.keysym(for: scalar)
            c.sendKey(sym, down: true)
            c.sendKey(sym, down: false)
        }
    }

    func sendCtrlAltDel() {
        guard let c = connection else { return }
        for s: UInt32 in [0xffe3, 0xffe9, 0xffff] { c.sendKey(s, down: true) }
        for s: UInt32 in [0xffff, 0xffe9, 0xffe3] { c.sendKey(s, down: false) }
    }

    func snapshot() -> CGImage? { lastImage }
    func refresh() { connection?.requestFullRefresh() }
}

/// Keeps track of open sessions so other windows (e.g. Multiview) can reach them.
@MainActor
@Observable
final class SessionRegistry {
    static let shared = SessionRegistry()
    var controlSessions: [UUID: VNCSession] = [:]   // keyed by machine id
}
