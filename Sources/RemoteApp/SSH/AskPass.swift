//
//  AskPass.swift
//  Remote Control
//
//  Copyright © 2026 Advandz Technologies, LLC.
//

import Foundation

/// When OpenSSH needs a password it runs `$SSH_ASKPASS "<prompt>"`. We point that at
/// our own executable; in that mode the app prints the Keychain password and exits
/// before any UI is created.
enum AskPass {
    /// Environment variable naming the Keychain account the helper should read.
    static let accountKey = "REMOTEAPP_ASKPASS_ACCOUNT"

    /// `RemoteControl --keychain-selftest`: saves a random credential, reads it back through a
    /// child askpass process exactly as ssh would, then deletes it. Prints PASS/FAIL.
    static func runSelfTestIfRequested() -> Bool {
        guard CommandLine.arguments.contains("--keychain-selftest"),
              let exe = Bundle.main.executablePath else { return false }
        let account = "selftest-\(UUID().uuidString)"
        let secret = UUID().uuidString
        guard KeychainService.save(Credential(username: "selftest", password: secret),
                                   kind: .ssh, account: account, label: "self-test") else {
            print("FAIL: could not save"); exit(1)
        }
        // exit() skips this defer, so the explicit deletes below are what actually clean up.
        defer { KeychainService.delete(kind: .ssh, account: account) }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = ["selftest@host's password: "]
        var env = ProcessInfo.processInfo.environment
        env[accountKey] = account
        env["SSH_ASKPASS_REQUIRE"] = "force"
        p.environment = env
        let pipe = Pipe()
        p.standardOutput = pipe
        try? p.run()
        // A hang usually means the Keychain is showing an access prompt to the child process.
        let deadline = Date().addingTimeInterval(10)
        while p.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        if p.isRunning {
            p.terminate()
            print("FAIL: askpass helper timed out (Keychain prompt?)")
            KeychainService.delete(kind: .ssh, account: account)
            exit(1)
        }
        let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .trimmingCharacters(in: .newlines)
        let ok = p.terminationStatus == 0 && out == secret
        print(ok ? "PASS" : "FAIL: status \(p.terminationStatus), output mismatch")
        KeychainService.delete(kind: .ssh, account: account)
        exit(ok ? 0 : 1)
    }

    /// Returns true if the process ran as an askpass helper (and should exit).
    /// Called at launch, before any UI is created.
    static func handleIfNeeded() -> Bool {
        if runSelfTestIfRequested() { return true }
        let env = ProcessInfo.processInfo.environment
        guard let account = env[accountKey],
              env["SSH_ASKPASS_REQUIRE"] != nil || CommandLine.arguments.count > 1 else { return false }
        // Only act when invoked with a prompt argument (as ssh does).
        guard CommandLine.arguments.count >= 2 else { return false }
        let prompt = CommandLine.arguments[1].lowercased()

        if prompt.contains("yes/no") || prompt.contains("fingerprint") {
            // Never auto-accept changed or unknown host keys through askpass.
            print("no")
            exit(0)
        }
        // Key passphrase prompts mention "passphrase"; fall back to the login password if none is saved.
        let kind: KeychainService.Kind = prompt.contains("passphrase") ? .keyPassphrase : .ssh
        if let cred = KeychainService.load(kind: kind, account: account)
            ?? KeychainService.load(kind: .ssh, account: account) {
            print(cred.password)
            exit(0)
        }
        // Non-zero exit tells ssh no password is available.
        exit(1)
    }
}
