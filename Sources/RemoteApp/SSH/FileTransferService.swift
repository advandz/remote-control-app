//
//  FileTransferService.swift
//  Remote Control
//
//  Copyright © 2026 Advandz Technologies, LLC.
//

import Foundation

/// One entry in a local or remote file listing.
struct FileItem: Identifiable, Hashable {
    var id: String { path }
    var name: String
    var path: String
    var isDirectory: Bool
    var size: Int64
    /// Display string; for remote items it is the date as `ls -l` prints it.
    var modified: String
}

/// An sftp operation failed; carries the cleaned-up error output.
enum FileTransferError: LocalizedError {
    case failed(String)
    var errorDescription: String? { if case .failed(let m) = self { return m }; return nil }
}

/// File listing and transfer over SFTP (works with macOS, Linux and Windows OpenSSH servers).
/// Each operation runs the system `sftp` in batch mode with a generated command script.
enum FileTransferService {
    // MARK: - Path helpers

    /// Double-quotes a path for an sftp batch command, escaping backslashes and quotes.
    static func quote(_ path: String) -> String {
        "\"" + path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    static func join(_ dir: String, _ name: String) -> String {
        dir.hasSuffix("/") ? dir + name : dir + "/" + name
    }

    /// Parent directory of a remote path, ignoring trailing slashes; "/" at the top.
    static func parent(_ path: String) -> String {
        var p = path
        while p.count > 1 && p.hasSuffix("/") { p.removeLast() }
        guard let idx = p.lastIndex(of: "/") else { return "/" }
        let par = String(p[..<idx])
        return par.isEmpty ? "/" : par
    }

    // MARK: - Running sftp

    /// Runs `commands` as an sftp batch script (read from stdin) against `machine`.
    @MainActor
    static func sftp(_ machine: Machine, commands: [String], timeout: TimeInterval = 600,
                     onOutput: (@Sendable (String) -> Void)? = nil) async -> ProcessResult {
        let t = SSHService.target(for: machine)
        var args = ["-o", "BatchMode=no"]   // must precede -b, which would otherwise force BatchMode=yes
        args += SSHService.commonOptions(t, interactive: true, portFlag: "-P")
        // With a saved password, allow exactly one askpass attempt; without one, fail fast
        // instead of waiting on a prompt nobody can answer.
        if t.hasPassword { args += ["-o", "NumberOfPasswordPrompts=1"] }
        else { args += ["-o", "PasswordAuthentication=no", "-o", "KbdInteractiveAuthentication=no"] }
        args += ["-b", "-", t.destination]
        let script = commands.joined(separator: "\n") + "\n"
        return await ProcessRunner.run(SSHService.sftpPath, args, environment: SSHService.environment(t),
                                       stdin: script, timeout: timeout, onOutput: onOutput)
    }

    // MARK: - Listing

    /// Lists a remote directory (the login directory if `path` is nil) by parsing `pwd` and `ls -la` output.
    /// Returns the resolved directory and its entries, folders first.
    @MainActor
    static func listRemote(_ machine: Machine, path: String?) async throws -> (path: String, items: [FileItem]) {
        var cmds: [String] = []
        if let path, !path.isEmpty { cmds.append("cd \(quote(path))") }
        cmds += ["pwd", "ls -la"]
        let r = await sftp(machine, commands: cmds, timeout: 30)
        guard r.exitCode == 0 else {
            throw FileTransferError.failed(cleanError(r))
        }
        var cwd = path ?? "/"
        var items: [FileItem] = []
        for raw in r.stdout.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = String(raw)
            // Batch mode echoes each command prefixed with "sftp>".
            if line.hasPrefix("sftp>") { continue }
            if line.hasPrefix("Remote working directory: ") {
                cwd = String(line.dropFirst("Remote working directory: ".count)).trimmingCharacters(in: .whitespaces)
                continue
            }
            // `ls -l` columns: mode, links, owner, group, size, month, day, time/year, name.
            // maxSplits keeps spaces inside the name intact.
            let fields = line.split(separator: " ", maxSplits: 8, omittingEmptySubsequences: true)
            guard fields.count == 9, let first = fields.first?.first, "-dlcbps".contains(first) else { continue }
            let name = String(fields[8])
            if name == "." || name == ".." { continue }
            var displayName = name
            // Symlinks print as "name -> target"; keep the name and treat them as folders.
            if first == "l", let arrow = name.range(of: " -> ") { displayName = String(name[..<arrow.lowerBound]) }
            items.append(FileItem(name: displayName, path: join(cwd, displayName), isDirectory: first == "d" || first == "l",
                                  size: Int64(fields[4]) ?? 0, modified: "\(fields[5]) \(fields[6]) \(fields[7])"))
        }
        items.sort { ($0.isDirectory ? 0 : 1, $0.name.lowercased()) < ($1.isDirectory ? 0 : 1, $1.name.lowercased()) }
        return (cwd, items)
    }

    /// Lists a local directory (hidden files skipped), folders first.
    static func listLocal(_ path: String) throws -> [FileItem] {
        let fm = FileManager.default
        let url = URL(fileURLWithPath: path)
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey]
        let contents = try fm.contentsOfDirectory(at: url, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])
        let fmt = DateFormatter()
        fmt.dateStyle = .medium; fmt.timeStyle = .short
        return contents.compactMap { u in
            let v = try? u.resourceValues(forKeys: Set(keys))
            return FileItem(name: u.lastPathComponent, path: u.path, isDirectory: v?.isDirectory ?? false,
                            size: Int64(v?.fileSize ?? 0), modified: v?.contentModificationDate.map(fmt.string) ?? "")
        }.sorted { ($0.isDirectory ? 0 : 1, $0.name.lowercased()) < ($1.isDirectory ? 0 : 1, $1.name.lowercased()) }
    }

    // MARK: - Transfers

    /// Uploads local files or folders (recursively) into `remoteDir`.
    @MainActor
    static func upload(_ localPaths: [String], to machine: Machine, remoteDir: String,
                       onOutput: (@Sendable (String) -> Void)? = nil) async throws {
        var cmds = ["cd \(quote(remoteDir))"]
        for p in localPaths { cmds.append("put -r \(quote(p))") }
        let r = await sftp(machine, commands: cmds, onOutput: onOutput)
        if r.exitCode != 0 { throw FileTransferError.failed(cleanError(r)) }
    }

    /// Downloads remote files or folders (recursively) into `localDir`.
    @MainActor
    static func download(_ remotePaths: [String], from machine: Machine, localDir: String,
                         onOutput: (@Sendable (String) -> Void)? = nil) async throws {
        var cmds = ["lcd \(quote(localDir))"]
        for p in remotePaths { cmds.append("get -r \(quote(p))") }
        let r = await sftp(machine, commands: cmds, onOutput: onOutput)
        if r.exitCode != 0 { throw FileTransferError.failed(cleanError(r)) }
    }

    /// Remote → remote copy staged through a temporary local directory.
    @MainActor
    static func copyBetween(_ remotePaths: [String], from source: Machine, to dest: Machine, remoteDir: String,
                            onOutput: (@Sendable (String) -> Void)? = nil) async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("Remote-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        try await download(remotePaths, from: source, localDir: tmp.path, onOutput: onOutput)
        let staged = try FileManager.default.contentsOfDirectory(atPath: tmp.path).map { tmp.appendingPathComponent($0).path }
        try await upload(staged, to: dest, remoteDir: remoteDir, onOutput: onOutput)
    }

    // MARK: - Remote file operations

    @MainActor
    static func makeDirectory(_ machine: Machine, path: String) async throws {
        let r = await sftp(machine, commands: ["mkdir \(quote(path))"], timeout: 30)
        if r.exitCode != 0 { throw FileTransferError.failed(cleanError(r)) }
    }

    /// Deletes a remote file, or an empty directory (sftp's rmdir isn't recursive).
    @MainActor
    static func delete(_ machine: Machine, item: FileItem) async throws {
        let r = await sftp(machine, commands: [item.isDirectory ? "rmdir \(quote(item.path))" : "rm \(quote(item.path))"],
                           timeout: 30)
        if r.exitCode != 0 { throw FileTransferError.failed(cleanError(r)) }
    }

    /// Short error message from sftp output: the last three meaningful lines, without
    /// echoed commands and known-hosts noise.
    static func cleanError(_ r: ProcessResult) -> String {
        let lines = (r.stderr + "\n" + r.stdout).split(separator: "\n").map(String.init)
            .filter {
                !$0.hasPrefix("sftp>") && !$0.trimmingCharacters(in: .whitespaces).isEmpty
                    && !$0.hasPrefix("Warning: Permanently added")
            }
        if r.timedOut { return String(localized: "Timed out") }
        return lines.suffix(3).joined(separator: "\n").ifEmpty(String(localized: "sftp exited with status \(Int(r.exitCode))"))
    }
}

extension String {
    /// Returns `fallback` when the string is empty.
    func ifEmpty(_ fallback: String) -> String { isEmpty ? fallback : self }
}
