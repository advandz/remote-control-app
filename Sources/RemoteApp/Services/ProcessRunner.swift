//
//  ProcessRunner.swift
//  Remote Control
//
//  Copyright © 2026 Advandz Technologies, LLC.
//

import Foundation

struct ProcessResult {
    var exitCode: Int32
    var stdout: String
    var stderr: String
    var timedOut = false
    var combined: String {
        [stdout, stderr].filter { !$0.isEmpty }.joined(separator: stdout.hasSuffix("\n") || stdout.isEmpty ? "" : "\n")
    }
}

/// Runs external tools (ssh, sftp, arp…) asynchronously with streaming output and cancellation.
final class ProcessRunner: @unchecked Sendable {
    private let process = Process()
    private let lock = NSLock()
    private var out = Data()
    private var err = Data()
    private var didTimeOut = false

    static func run(_ path: String, _ args: [String], environment: [String: String]? = nil, stdin: String? = nil,
                    timeout: TimeInterval = 60, onOutput: (@Sendable (String) -> Void)? = nil) async -> ProcessResult {
        let runner = ProcessRunner()
        return await runner.execute(path, args, environment: environment, stdin: stdin, timeout: timeout, onOutput: onOutput)
    }

    func cancel() {
        if process.isRunning { process.terminate() }
    }

    func execute(_ path: String, _ args: [String], environment: [String: String]?, stdin: String?,
                 timeout: TimeInterval, onOutput: (@Sendable (String) -> Void)?) async -> ProcessResult {
        await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<ProcessResult, Never>) in
                process.executableURL = URL(fileURLWithPath: path)
                process.arguments = args
                if let environment { process.environment = environment }
                let outPipe = Pipe(), errPipe = Pipe(), inPipe = Pipe()
                process.standardOutput = outPipe
                process.standardError = errPipe
                process.standardInput = inPipe

                outPipe.fileHandleForReading.readabilityHandler = { [weak self] h in
                    let d = h.availableData
                    guard !d.isEmpty, let self else { return }
                    self.lock.withLock { self.out.append(d) }
                    onOutput?(String(decoding: d, as: UTF8.self))
                }
                errPipe.fileHandleForReading.readabilityHandler = { [weak self] h in
                    let d = h.availableData
                    guard !d.isEmpty, let self else { return }
                    self.lock.withLock { self.err.append(d) }
                    onOutput?(String(decoding: d, as: UTF8.self))
                }

                let timer = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    self.lock.withLock { self.didTimeOut = true }
                    self.cancel()
                }
                process.terminationHandler = { [weak self] p in
                    timer.cancel()
                    outPipe.fileHandleForReading.readabilityHandler = nil
                    errPipe.fileHandleForReading.readabilityHandler = nil
                    let restOut = outPipe.fileHandleForReading.readDataToEndOfFile()
                    let restErr = errPipe.fileHandleForReading.readDataToEndOfFile()
                    guard let self else { return }
                    let (o, e) = self.lock.withLock { () -> (Data, Data) in
                        self.out.append(restOut); self.err.append(restErr)
                        return (self.out, self.err)
                    }
                    if !restOut.isEmpty { onOutput?(String(decoding: restOut, as: UTF8.self)) }
                    if !restErr.isEmpty { onOutput?(String(decoding: restErr, as: UTF8.self)) }
                    cont.resume(returning: ProcessResult(exitCode: p.terminationStatus,
                                                         stdout: String(decoding: o, as: UTF8.self),
                                                         stderr: String(decoding: e, as: UTF8.self),
                                                         timedOut: self.lock.withLock { self.didTimeOut }))
                }
                do {
                    try process.run()
                    if let stdin { inPipe.fileHandleForWriting.write(Data(stdin.utf8)) }
                    try? inPipe.fileHandleForWriting.close()
                    if timeout > 0 { DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer) }
                } catch {
                    cont.resume(returning: ProcessResult(exitCode: -1, stdout: "", stderr: error.localizedDescription))
                }
            }
        } onCancel: {
            self.cancel()
        }
    }
}
