//
//  RemoteApp.swift
//  Remote Control
//
//  Copyright © 2026 Advandz Technologies, LLC.
//

import SwiftUI
import AppKit

/// Identifies a Screen Sharing window: which machine, and whether to start in observe (view-only) mode.
struct ScreenRequest: Codable, Hashable {
    var machineID: UUID
    var observe: Bool
}

/// Identifies a Batch window: the target machines and what to run on them.
struct BatchRequest: Codable, Hashable {
    /// A shell command typed by the user, a power action (by `PowerAction` raw value), or curtain on/off.
    enum Mode: Codable, Hashable {
        case command
        case power(String)
        case curtain(Bool)
    }
    var ids: [UUID]
    var mode: Mode
}

/// Process entry point. Kept separate from the SwiftUI `App` so the askpass helper path can exit
/// before any UI is created.
@main
enum Entry {
    static func main() {
        // When OpenSSH invokes us as SSH_ASKPASS, answer from the Keychain and exit.
        if AskPass.handleIfNeeded() { return }
        RemoteDesktopApp.main()
    }
}

/// Handles launch-time setup: activation, `--light`/`--dark` overrides, demo window sizing and update checks.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        let args = CommandLine.arguments
        if args.contains("--light") { NSApp.appearance = NSAppearance(named: .aqua) }
        if args.contains("--dark") { NSApp.appearance = NSAppearance(named: .darkAqua) }
        if DemoData.isEnabled {
            // A consistent window size for README screenshots.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                guard let window = NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain }) else { return }
                window.setContentSize(NSSize(width: 1400, height: 860))
                window.center()
            }
        }
        NSApp.activate()
        // Look for a newer release on GitHub shortly after launch, then daily. Demo mode stays offline.
        if !DemoData.isEnabled { Updater.shared.start() }
    }

    /// Keep running with no windows open, as Mac apps usually do.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

/// App-wide UI state shared between menu commands and the main window.
@MainActor @Observable
final class AppUI {
    static let shared = AppUI()
    /// Settings are shown as a sheet on the main window rather than in a separate window.
    var showSettings = false
}

/// The SwiftUI app: the main window plus one window group per tool (screen, multiview, terminal, batch, files).
struct RemoteDesktopApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @State private var store = MachineStore.shared
    @State private var settings = AppSettings.shared
    @State private var ui = AppUI.shared

    var body: some Scene {
        Window("Remote Control", id: "main") {
            ContentView()
                .environment(store)
                .environment(settings)
                .frame(minWidth: 900, minHeight: 520)
                .sheet(isPresented: Binding(get: { ui.showSettings }, set: { ui.showSettings = $0 })) {
                    SettingsView()
                        .environment(store).environment(settings)
                }
        }
        .defaultSize(width: 1180, height: 720)
        .commands { AppCommands(store: store, settings: settings) }

        WindowGroup("Screen Sharing", id: "screen", for: ScreenRequest.self) { $req in
            if let req, let m = store.machine(req.machineID) {
                ScreenSharingWindow(machine: m, startObserving: req.observe)
                    .environment(store).environment(settings)
            }
        }
        .defaultSize(width: 1280, height: 800)
        .windowToolbarStyle(.unifiedCompact)

        WindowGroup("Multiview", id: "multiview", for: [UUID].self) { $ids in
            MultiviewWindow(ids: ids ?? [])
                .environment(store).environment(settings)
        }
        .defaultSize(width: 1300, height: 820)

        WindowGroup("Terminal", id: "terminal", for: UUID.self) { $id in
            if let id, let m = store.machine(id) {
                TerminalWindow(machine: m).environment(store)
            }
        }
        .defaultSize(width: 860, height: 540)

        WindowGroup("Batch", id: "batch", for: BatchRequest.self) { $req in
            if let req {
                BatchCommandView(request: req)
                    .environment(store).environment(settings)
            }
        }
        .defaultSize(width: 900, height: 680)

        WindowGroup("File Transfer", id: "files", for: [UUID].self) { $ids in
            FileTransferView(ids: ids ?? [])
                .environment(store).environment(settings)
        }
        .defaultSize(width: 1100, height: 680)
    }
}

/// Menu bar commands: Settings, Check for Updates, Scan Network and Refresh Status.
struct AppCommands: Commands {
    var store: MachineStore
    var settings: AppSettings
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") {
                openWindow(id: "main")
                AppUI.shared.showSettings = true
            }
            .keyboardShortcut(",", modifiers: .command)
        }
        CommandGroup(after: .appInfo) {
            Button("Check for Updates…") { Updater.shared.checkForUpdates(nil) }
        }
        CommandGroup(after: .newItem) {
            Button("Scan Network") { store.startScan(settings: settings) }
                .keyboardShortcut("r", modifiers: [.command, .shift])
            Button("Refresh Status") { Task { await store.refreshStatus() } }
                .keyboardShortcut("r", modifiers: [.command, .option])
        }
    }
}
