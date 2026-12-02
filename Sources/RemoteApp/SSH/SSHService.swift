//
//  SSHService.swift
//  Remote Control
//
//  Copyright © 2026 Advandz Technologies, LLC.
//

import Foundation

/// Builds invocations of the system OpenSSH tools (`ssh`, `sftp`).
/// Passwords never appear in argv or the environment: the app acts as its own
/// SSH_ASKPASS helper and reads the password from the Keychain (see AskPass.swift).
enum SSHService {
    static let sshPath = "/usr/bin/ssh"
    static let sftpPath = "/usr/bin/sftp"

    /// Everything needed to reach one machine over SSH.
    struct Target {
        var machine: Machine
        var username: String
        /// Keychain account holding the password; nil means key or agent authentication only.
        var keychainAccount: String?
        var keyPath: String?

        var destination: String { username.isEmpty ? machine.address : "\(username)@\(machine.address)" }
        var hasPassword: Bool { keychainAccount != nil }
    }

    /// Resolves the user name and saved credential for `machine`.
    /// The machine's own user name wins; otherwise the one stored with the Keychain credential is used.
    static func target(for machine: Machine) -> Target {
        let account = KeychainService.resolvedAccount(kind: .ssh, machine: machine)
        var user = machine.username ?? ""
        if user.isEmpty, let account, let cred = KeychainService.load(kind: .ssh, account: account) { user = cred.username }
        return Target(machine: machine, username: user, keychainAccount: account, keyPath: machine.sshKeyPath)
    }

    /// Options shared by ssh and sftp. sftp spells the port flag `-P`, hence `portFlag`.
    /// Non-interactive runs must never wait on a prompt: one askpass attempt with a saved
    /// password, otherwise BatchMode.
    @MainActor
    static func commonOptions(_ t: Target, interactive: Bool, portFlag: String = "-p") -> [String] {
        var args = [portFlag, String(t.machine.sshPort),
                    "-o", "ConnectTimeout=10",
                    "-o", "ServerAliveInterval=20",
                    "-o", "StrictHostKeyChecking=\(AppSettings.shared.sshStrictHostKeys ? "yes" : "accept-new")"]
        if let key = t.keyPath, !key.isEmpty {
            args += ["-i", (key as NSString).expandingTildeInPath]
        }
        if !interactive {
            if t.hasPassword {
                args += ["-o", "NumberOfPasswordPrompts=1"]
            } else {
                args += ["-o", "BatchMode=yes"]
            }
        }
        return args
    }

    /// Environment for ssh/sftp. With a saved password it routes prompts to our askpass helper.
    static func environment(_ t: Target) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        // Apps launched from Finder often lack these, which breaks remote terminals and UTF-8 names.
        env["TERM"] = env["TERM"] ?? "xterm-256color"
        env["LANG"] = env["LANG"] ?? "en_US.UTF-8"
        if let account = t.keychainAccount, let exe = Bundle.main.executablePath {
            env["SSH_ASKPASS"] = exe
            // "force" makes ssh use askpass even when a terminal is attached.
            env["SSH_ASKPASS_REQUIRE"] = "force"
            // Older ssh versions only consult SSH_ASKPASS when DISPLAY is set.
            env["DISPLAY"] = env["DISPLAY"] ?? ":0"
            env[AskPass.accountKey] = account
        } else {
            env.removeValue(forKey: "SSH_ASKPASS")
        }
        return env
    }

    /// `environment(_:)` as "KEY=value" strings, for APIs that take an envp array.
    static func environmentArray(_ t: Target) -> [String] {
        environment(t).map { "\($0.key)=\($0.value)" }
    }

    /// Single-quotes a string for POSIX shells.
    static func shellQuote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Wraps a command for remote execution, adding sudo for Unix targets if requested.
    /// The returned stdin is always nil; `run` supplies the sudo password itself.
    static func remoteCommand(_ command: String, os: RemoteOS, asRoot: Bool) -> (command: String, stdin: String?) {
        guard asRoot, os != .windows else { return (command, nil) }
        return ("sudo -S -p '' sh -c \(shellQuote(command))", nil)
    }

    /// Runs one command on `machine` non-interactively and collects its output.
    /// With `asRoot` on Unix hosts the command runs under sudo, which reads the saved
    /// password from stdin (`-S`) without printing a prompt (`-p ''`).
    @MainActor
    static func run(machine: Machine, command: String, asRoot: Bool = false, timeout: TimeInterval = 120,
                    onOutput: (@Sendable (String) -> Void)? = nil) async -> ProcessResult {
        let t = target(for: machine)
        var cmd = command
        var stdin: String? = nil
        if asRoot && machine.os != .windows {
            cmd = "sudo -S -p '' sh -c \(shellQuote(command))"
            if let account = t.keychainAccount, let cred = KeychainService.load(kind: .ssh, account: account) {
                stdin = cred.password + "\n"
            }
        }
        // -T: no remote TTY, so output is clean and sudo reads stdin.
        let args = commonOptions(t, interactive: false) + ["-T", t.destination, cmd]
        let env = environment(t)
        return await ProcessRunner.run(sshPath, args, environment: env, stdin: stdin, timeout: timeout, onOutput: onOutput)
    }

    /// Arguments for an interactive session inside the embedded terminal.
    @MainActor
    static func interactiveArgs(_ t: Target) -> [String] {
        commonOptions(t, interactive: true) + ["-t", t.destination]
    }
}
