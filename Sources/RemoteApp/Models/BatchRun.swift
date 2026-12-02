//
//  BatchRun.swift
//  Remote Control
//
//  Copyright © 2026 Advandz Technologies, LLC.
//

import Foundation
import Observation

// MARK: - Power actions and presets

/// A power or session action that can be sent to many machines over SSH.
enum PowerAction: String, CaseIterable, Identifiable {
    case restart, shutdown, sleep, lockScreen, logOut
    var id: String { rawValue }

    var title: String {
        switch self {
        case .restart: return String(localized: "Restart")
        case .shutdown: return String(localized: "Shut Down")
        case .sleep: return String(localized: "Sleep")
        case .lockScreen: return String(localized: "Lock Screen")
        case .logOut: return String(localized: "Log Out")
        }
    }

    var symbol: String {
        switch self {
        case .restart: return "restart"
        case .shutdown: return "power"
        case .sleep: return "moon.zzz"
        case .lockScreen: return "lock"
        case .logOut: return "rectangle.portrait.and.arrow.right"
        }
    }

    /// Restart and shut down need root on macOS and Linux; the others run as the logged-in user.
    var needsRoot: Bool { self == .restart || self == .shutdown }

    /// The shell command for this action on the given OS. Linux and unknown systems get systemd
    /// commands with a classic fallback.
    func command(for os: RemoteOS) -> String {
        switch (self, os) {
        case (.restart, .windows): return "shutdown /r /t 0"
        case (.shutdown, .windows): return "shutdown /s /t 0"
        case (.sleep, .windows): return "rundll32.exe powrprof.dll,SetSuspendState 0,1,0"
        case (.lockScreen, .windows): return "tsdiscon console"
        case (.logOut, .windows): return "logoff console"
        case (.restart, .macOS): return "shutdown -r now"
        case (.shutdown, .macOS): return "shutdown -h now"
        case (.sleep, .macOS): return "pmset sleepnow"
        case (.lockScreen, .macOS): return "pmset displaysleepnow"
        case (.logOut, .macOS): return "launchctl bootout gui/$(id -u)"
        case (.restart, _): return "systemctl reboot || shutdown -r now"
        case (.shutdown, _): return "systemctl poweroff || shutdown -h now"
        case (.sleep, _): return "systemctl suspend"
        case (.lockScreen, _): return "loginctl lock-sessions"
        case (.logOut, _): return "loginctl terminate-user \"$USER\""
        }
    }
}

/// A ready-made command offered in the Batch window, with Unix and Windows variants.
struct CommandPreset: Identifiable {
    var id: String { title }
    var title: String
    var unix: String
    var windows: String

    static let all: [CommandPreset] = [
        .init(
            title: String(localized: "System info"),
            unix: "uname -a; (sw_vers 2>/dev/null || cat /etc/os-release 2>/dev/null | head -3)",
            windows: "systeminfo | findstr /B /C:\"OS Name\" /C:\"OS Version\" /C:\"System Model\""
        ),
        .init(
            title: String(localized: "Uptime"),
            unix: "uptime",
            windows: "powershell -NoProfile -Command \"(Get-Date) - (gcim Win32_OperatingSystem).LastBootUpTime\""
        ),
        .init(title: String(localized: "Disk usage"), unix: "df -h", windows: "wmic logicaldisk get caption,freespace,size"),
        .init(title: String(localized: "Logged-in users"), unix: "who", windows: "query user"),
        .init(
            title: String(localized: "Top processes"),
            unix: "ps aux | sort -nrk 3 | head -10",
            windows: "tasklist /FI \"CPUTIME gt 00:01:00\""
        ),
        .init(
            title: String(localized: "Network addresses"),
            unix: "ifconfig 2>/dev/null | grep 'inet ' || ip -4 addr",
            windows: "ipconfig"
        ),
        .init(title: String(localized: "Software updates (macOS)"), unix: "softwareupdate -l", windows: "echo Not applicable"),
        .init(
            title: String(localized: "Package updates (Debian/Ubuntu)"),
            unix: "apt list --upgradable 2>/dev/null | head -30",
            windows: "echo Not applicable"
        )
    ]
}

// MARK: - Batch run

/// One batch job across several machines: tracks per-host status and output, and runs the work
/// with bounded concurrency so a large fleet doesn't open hundreds of SSH sessions at once.
@MainActor
@Observable
final class BatchRun: Identifiable {
    enum Status: Equatable { case pending, running, success, failed(String), cancelled }

    /// Progress and output for one machine in the run.
    struct HostResult: Identifiable {
        var id: UUID { machine.id }
        var machine: Machine
        var status: Status = .pending
        var output = ""
        var exitCode: Int32?
        var started: Date?
        var finished: Date?
        var duration: TimeInterval? { started.flatMap { s in finished.map { $0.timeIntervalSince(s) } } }
    }

    let id = UUID()
    let title: String
    var results: [HostResult]
    var isRunning = false
    private var task: Task<Void, Never>?

    init(title: String, machines: [Machine]) {
        self.title = title
        results = machines.map { HostResult(machine: $0) }
    }

    /// Hosts that have finished, whatever the outcome.
    var completed: Int { results.filter { $0.status != .pending && $0.status != .running }.count }
    var succeeded: Int { results.filter { $0.status == .success }.count }

    private func update(_ id: UUID, _ body: (inout HostResult) -> Void) {
        if let i = results.firstIndex(where: { $0.id == id }) { body(&results[i]) }
    }

    /// Runs `commandFor(machine)` on every host over SSH with bounded concurrency.
    func start(asRoot: Bool, timeout: TimeInterval, concurrency: Int, commandFor: @escaping (Machine) -> String?) {
        isRunning = true
        let machines = results.map(\.machine)
        task = Task {
            await withTaskGroup(of: Void.self) { group in
                var it = machines.makeIterator()
                func addNext() -> Bool {
                    guard let m = it.next() else { return false }
                    group.addTask { await self.runOne(m, asRoot: asRoot, timeout: timeout, commandFor: commandFor) }
                    return true
                }
                for _ in 0..<max(1, concurrency) { if !addNext() { break } }
                while await group.next() != nil {
                    if Task.isCancelled { break }
                    _ = addNext()
                }
            }
            for r in results where r.status == .pending { update(r.id) { $0.status = .cancelled } }
            isRunning = false
        }
    }

    /// Runs the command on one machine and records the outcome.
    private func runOne(_ m: Machine, asRoot: Bool, timeout: TimeInterval, commandFor: (Machine) -> String?) async {
        guard let cmd = commandFor(m) else {
            update(m.id) { $0.status = .failed(String(localized: "Not supported for \(m.os.label)")) }
            return
        }
        guard m.canSSH else {
            update(m.id) { $0.status = .failed(String(localized: "SSH (Remote Login) is not enabled on this computer")) }
            return
        }
        update(m.id) { $0.status = .running; $0.started = Date() }
        let id = m.id
        let result = await SSHService.run(machine: m, command: cmd, asRoot: asRoot, timeout: timeout) { chunk in
            Task { @MainActor [weak self] in self?.update(id) { $0.output += chunk } }
        }
        // Output chunks are delivered via separate main-actor tasks; give them a moment to land
        // so the final status isn't written before the last of the output.
        try? await Task.sleep(for: .milliseconds(50))
        update(id) {
            $0.finished = Date()
            $0.exitCode = result.exitCode
            if $0.output.isEmpty { $0.output = result.combined }
            if result.timedOut { $0.status = .failed(String(localized: "Timed out")) }
            else if result.exitCode == 0 { $0.status = .success }
            // OpenSSH exits with 255 when the connection itself fails.
            else if result.exitCode == 255 { $0.status = .failed(String(localized: "SSH connection failed")) }
            else { $0.status = .failed(String(localized: "Exit code \(Int(result.exitCode))")) }
        }
    }

    /// Runs an arbitrary async operation per host (used for WOL, file copies, curtain…).
    func startCustom(
        concurrency: Int = 8,
        operation: @escaping @MainActor (Machine, @escaping @Sendable (String) -> Void) async throws -> Void
    ) {
        isRunning = true
        let machines = results.map(\.machine)
        task = Task {
            await withTaskGroup(of: Void.self) { group in
                var it = machines.makeIterator()
                func addNext() -> Bool {
                    guard let m = it.next() else { return false }
                    group.addTask { @MainActor in
                        let id = m.id
                        self.update(id) { $0.status = .running; $0.started = Date() }
                        do {
                            try await operation(m) { chunk in
                                Task { @MainActor [weak self] in self?.update(id) { $0.output += chunk } }
                            }
                            self.update(id) { $0.status = .success; $0.finished = Date() }
                        } catch {
                            self.update(id) { $0.status = .failed(error.localizedDescription); $0.finished = Date() }
                        }
                    }
                    return true
                }
                for _ in 0..<max(1, concurrency) { if !addNext() { break } }
                while await group.next() != nil { _ = addNext() }
            }
            isRunning = false
        }
    }

    /// Cancels the run; `start` then marks hosts that never started as cancelled.
    func cancel() {
        task?.cancel()
        isRunning = false
    }
}
