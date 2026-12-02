//
//  Updater.swift
//  Remote Control
//
//  Copyright © 2026 Advandz Technologies, LLC.
//

import AppKit
import SwiftUI

// MARK: - Versions

/// A release version such as 1.2.3, parsed from a tag like "v1.2.3".
/// Pre-release tags ("1.2.0-beta") and anything that isn't numeric are ignored.
struct AppVersion: Comparable, CustomStringConvertible {
    let components: [Int]

    init?(_ string: String) {
        var text = string.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.first == "v" || text.first == "V" { text.removeFirst() }
        guard !text.isEmpty, !text.contains("-"), !text.contains("+") else { return nil }
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...4).contains(parts.count) else { return nil }
        var numbers: [Int] = []
        for part in parts {
            guard !part.isEmpty, part.allSatisfy(\.isASCII), let number = Int(part), number >= 0 else { return nil }
            numbers.append(number)
        }
        components = numbers
    }

    private func padded(to count: Int) -> [Int] {
        components + Array(repeating: 0, count: max(0, count - components.count))
    }

    // Missing components count as zero, so 1.2 == 1.2.0.
    static func < (a: AppVersion, b: AppVersion) -> Bool {
        let n = max(a.components.count, b.components.count)
        return a.padded(to: n).lexicographicallyPrecedes(b.padded(to: n))
    }

    static func == (a: AppVersion, b: AppVersion) -> Bool {
        let n = max(a.components.count, b.components.count)
        return a.padded(to: n) == b.padded(to: n)
    }

    var description: String { padded(to: 3).map(String.init).joined(separator: ".") }

    /// The version of the running app.
    static var current: AppVersion {
        AppVersion(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "") ?? AppVersion("0")!
    }

    /// The newest release version among tag names, with the tag it came from.
    static func newest(in tags: [String]) -> (tag: String, version: AppVersion)? {
        tags.compactMap { tag in AppVersion(tag).map { (tag, $0) } }.max { $0.1 < $1.1 }
    }
}

// MARK: - GitHub

/// A newer release found on GitHub.
struct AvailableUpdate {
    let version: AppVersion
    let tag: String
    let notes: String
    /// The disk image attached to the tag's GitHub release, if there is one.
    let downloadURL: URL?
    /// The signature file (`<image>.sig`) attached next to it. Without one, nothing is installed.
    let signatureURL: URL?
    let pageURL: URL
}

/// Why an update check or install failed, with a user-facing description.
enum UpdateError: LocalizedError {
    case server(Int)
    case invalidDownload(String)
    case installFailed(String)

    var errorDescription: String? {
        switch self {
        case .server(let status): String(localized: "GitHub responded with an error (HTTP \(status)).")
        case .invalidDownload(let reason), .installFailed(let reason): reason
        }
    }
}

/// The parts of the GitHub API's tag and release JSON that the updater reads.
private struct GitHubTag: Decodable { let name: String }

private struct GitHubRelease: Decodable {
    struct Asset: Decodable {
        let name: String
        let browserDownloadURL: URL
        enum CodingKeys: String, CodingKey { case name, browserDownloadURL = "browser_download_url" }
    }
    let body: String?
    let htmlURL: URL?
    let assets: [Asset]
    enum CodingKeys: String, CodingKey { case body, assets, htmlURL = "html_url" }
}

// MARK: - Updater

/// Checks the GitHub repository's tags for a newer version and offers to
/// install it, remind later, or skip that version.
@MainActor
final class Updater: NSObject {
    static let shared = Updater()
    static let repository = "advandz/remote-control-app"

    private var isChecking = false
    private var pendingUpdate: AvailableUpdate?
    private var installer: UpdateInstaller?
    private var timer: Timer?

    /// The API base URL. For testing only, the REMOTE_CONTROL_UPDATE_FEED environment variable can
    /// point it elsewhere. (A stored preference is deliberately not honoured: any program running
    /// as you could set it and have Remote Control install its own app.)
    private var feedOverride: String? { ProcessInfo.processInfo.environment["REMOTE_CONTROL_UPDATE_FEED"] }
    private var feedBase: String { feedOverride ?? "https://api.github.com/repos/\(Self.repository)" }

    // MARK: Scheduling

    /// Checks shortly after every launch, then again once a day while the app stays open.
    func start() {
        guard timer == nil else { return }               // only once, even if the window is reopened
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.check(userInitiated: false) }
        timer = Timer.scheduledTimer(withTimeInterval: 60 * 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkIfDue() }
        }
        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                // An update found while the app was in the background waits until it's in front.
                guard let self, let update = self.pendingUpdate else { return }
                self.pendingUpdate = nil
                self.present(update)
            }
        }
    }

    /// Runs an automatic check if the last one was more than a day ago.
    private func checkIfDue() {
        let defaults = UserDefaults.standard
        let last = defaults.double(forKey: "lastUpdateCheck")
        guard Date().timeIntervalSince1970 - last > 24 * 60 * 60 else { return }
        check(userInitiated: false)
    }

    // MARK: Checking

    /// Menu action: always reports the result, even when there's nothing new.
    @objc func checkForUpdates(_ sender: Any?) {
        check(userInitiated: true)
    }

    /// Looks for a newer release. Automatic checks stay silent unless there's an update to offer.
    func check(userInitiated: Bool) {
        if let installer {
            installer.bringToFront()
            return
        }
        guard !isChecking else { return }
        isChecking = true

        Task {
            defer { isChecking = false }
            do {
                let update = try await fetchNewestUpdate()
                UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "lastUpdateCheck")

                guard let update, update.version > .current else {
                    if userInitiated { showUpToDate() }
                    return
                }
                // Automatic checks respect "Skip This Version"; asking explicitly always shows it.
                let skipped = UserDefaults.standard.string(forKey: "skippedVersion")
                if !userInitiated, skipped == update.version.description { return }

                if userInitiated || NSApp.isActive {
                    present(update)
                } else {
                    pendingUpdate = update
                }
            } catch {
                if userInitiated { showCheckFailed(error) }
            }
        }
    }

    /// Finds the highest version tag, then its release for notes and the signed disk image.
    private func fetchNewestUpdate() async throws -> AvailableUpdate? {
        let tags: [GitHubTag] = try await get("tags?per_page=100")
        guard let newest = AppVersion.newest(in: tags.map(\.name)) else { return nil }

        let encodedTag = newest.tag.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? newest.tag
        let release: GitHubRelease? = try? await get("releases/tags/\(encodedTag)")
        let testing = feedOverride != nil
        let dmgAsset = release?.assets.first { $0.name.lowercased().hasSuffix(".dmg") }
        let dmg = dmgAsset?.browserDownloadURL
        let sig = dmgAsset.flatMap { dmgAsset in
            release?.assets.first { $0.name == dmgAsset.name + ".sig" }
        }?.browserDownloadURL
        let page = release?.htmlURL
            ?? URL(string: "https://github.com/\(Self.repository)/releases/tag/\(encodedTag)")!

        return AvailableUpdate(
            version: newest.version,
            tag: newest.tag,
            notes: release?.body?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            // URLs from the API response are only used if they point at GitHub.
            downloadURL: dmg.map { Self.isTrusted($0, testing: testing) } == true ? dmg : nil,
            signatureURL: sig.map { Self.isTrusted($0, testing: testing) } == true ? sig : nil,
            pageURL: page
        )
    }

    /// GETs and decodes a GitHub REST API path relative to the feed base.
    private func get<T: Decodable>(_ path: String) async throws -> T {
        guard let url = URL(string: "\(feedBase)/\(path)") else { throw UpdateError.server(0) }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("RemoteControl/\(AppVersion.current)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw UpdateError.server(status) }
        return try JSONDecoder().decode(T.self, from: data)
    }

    /// Downloads must come over HTTPS from GitHub (or, when testing, from this Mac).
    nonisolated static func isTrusted(_ url: URL, testing: Bool = false) -> Bool {
        let host = (url.host ?? "").lowercased()
        if testing {
            if url.scheme == "https" { return true }
            return url.scheme == "http" && ["127.0.0.1", "localhost", "::1"].contains(host)
        }
        guard url.scheme == "https" else { return false }
        return host == "github.com" || host.hasSuffix(".github.com") || host.hasSuffix(".githubusercontent.com")
    }

    // MARK: Prompts

    /// "Install Update", "Later" or "Skip This Version".
    private func present(_ update: AvailableUpdate) {
        NSApp.activate()
        let canInstall = update.downloadURL != nil && update.signatureURL != nil && UpdateInstaller.canReplaceRunningApp

        let alert = NSAlert()
        alert.icon = NSApp.applicationIconImage
        let newVersion = update.version.description, currentVersion = AppVersion.current.description
        alert.messageText = String(localized: "A new version of Remote Control is available")
        alert.informativeText = canInstall
            ? String(localized: "Remote Control \(newVersion) is available. You have \(currentVersion). Would you like to install it now? Remote Control will restart when it's done.")
            : String(localized: "Remote Control \(newVersion) is available. You have \(currentVersion).")
        if !update.notes.isEmpty {
            alert.accessoryView = Self.notesView(update.notes)
        }
        alert.addButton(withTitle: canInstall ? String(localized: "Install Update") : String(localized: "View Release"))
        let later = alert.addButton(withTitle: String(localized: "Later"))
        later.keyEquivalent = "\u{1b}"
        alert.addButton(withTitle: String(localized: "Skip This Version"))

        switch alert.runModal() {
        case .alertFirstButtonReturn:
            if canInstall {
                install(update)
            } else {
                NSWorkspace.shared.open(update.pageURL)
            }
        case .alertThirdButtonReturn:
            UserDefaults.standard.set(update.version.description, forKey: "skippedVersion")
        default:
            break   // Later: ask again at the next check
        }
    }

    /// Starts the download-and-install flow, keeping the installer alive until it finishes or fails.
    private func install(_ update: AvailableUpdate) {
        let installer = UpdateInstaller(update: update)
        installer.onFailure = { [weak self] error in
            self?.installer = nil
            self?.showInstallFailed(error, update: update)
        }
        installer.onCancel = { [weak self] in self?.installer = nil }
        self.installer = installer
        installer.start()
    }

    private func showUpToDate() {
        NSApp.activate()
        let alert = NSAlert()
        alert.icon = NSApp.applicationIconImage
        let version = AppVersion.current.description
        alert.messageText = String(localized: "You're up to date")
        alert.informativeText = String(localized: "Remote Control \(version) is the newest version available.")
        alert.runModal()
    }

    private func showCheckFailed(_ error: Error) {
        NSApp.activate()
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "Couldn't check for updates")
        alert.informativeText = error.localizedDescription
        alert.runModal()
    }

    private func showInstallFailed(_ error: Error, update: AvailableUpdate) {
        NSApp.activate()
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "Couldn't install the update")
        let version = update.version.description
        alert.informativeText = error.localizedDescription + "\n\n"
            + String(localized: "You can download Remote Control \(version) from GitHub instead.")
        alert.addButton(withTitle: String(localized: "Open GitHub"))
        alert.addButton(withTitle: String(localized: "Close"))
        if alert.runModal() == .alertFirstButtonReturn {
            NSWorkspace.shared.open(update.pageURL)
        }
    }

    /// Release notes from GitHub, shown under the alert text.
    private static func notesView(_ notes: String) -> NSView {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        let attributed = (try? NSMutableAttributedString(AttributedString(markdown: notes, options: options)))
            ?? NSMutableAttributedString(string: notes)
        let range = NSRange(location: 0, length: attributed.length)
        attributed.addAttribute(.foregroundColor, value: NSColor.labelColor, range: range)
        attributed.enumerateAttribute(.font, in: range) { value, subrange, _ in
            let base = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
            let font = (value as? NSFont).map { NSFontManager.shared.convert($0, toSize: base.pointSize) } ?? base
            attributed.addAttribute(.font, value: font, range: subrange)
        }

        // Fit short notes; scroll long ones.
        let width: CGFloat = 360
        let fitted = attributed.boundingRect(
            with: NSSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        ).height
        let height = min(max(ceil(fitted) + 12, 28), 160)
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        scroll.hasVerticalScroller = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        let text = NSTextView(frame: scroll.bounds)
        text.isEditable = false
        text.drawsBackground = false
        text.textContainerInset = NSSize(width: 0, height: 4)
        text.autoresizingMask = [.width]
        text.textStorage?.setAttributedString(attributed)
        scroll.documentView = text
        return scroll
    }
}

// MARK: - Installer

@MainActor
@Observable
/// Observable state for the install progress window.
private final class InstallProgress {
    var message = ""
    /// Download progress from 0 to 1; nil shows an indeterminate bar.
    var fraction: Double? = 0
    var canCancel = true
}

/// Downloads the release's disk image, checks the app inside it, and swaps it
/// in for the running copy once Remote Control quits, then relaunches.
@MainActor
final class UpdateInstaller: NSObject {
    let update: AvailableUpdate
    var onFailure: ((Error) -> Void)?
    var onCancel: (() -> Void)?

    private let progress = InstallProgress()
    private var window: NSWindow?
    private var task: URLSessionDownloadTask?
    private var signature = ""
    private var observation: NSKeyValueObservation?
    private let workDirectory = FileManager.default.temporaryDirectory
        .appendingPathComponent("RemoteControlUpdate-\(UUID().uuidString)", isDirectory: true)

    init(update: AvailableUpdate) {
        self.update = update
    }

    /// Updating replaces the app in place, so its folder must be writable and
    /// it mustn't be running from a disk image or a translocated copy.
    static var canReplaceRunningApp: Bool {
        let app = Bundle.main.bundleURL
        let path = app.path
        guard !path.contains("/AppTranslocation/") else { return false }
        let fm = FileManager.default
        return fm.isWritableFile(atPath: app.deletingLastPathComponent().path) && fm.isWritableFile(atPath: path)
    }

    /// Shows the progress window, fetches the signature, then downloads the image.
    func start() {
        guard let url = update.downloadURL, let signatureURL = update.signatureURL else { return }
        showWindow()
        let version = update.version.description
        progress.message = String(localized: "Downloading Remote Control \(version)…")
        Task {
            do {
                signature = try await Self.fetchSignature(signatureURL)
            } catch {
                fail(UpdateError.invalidDownload(String(localized: "The update has no valid signature, so it wasn't installed.")))
                return
            }
            beginDownload(url)
        }
    }

    /// The signature file is a short base64 line.
    nonisolated private static func fetchSignature(_ url: URL) async throws -> String {
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue("RemoteControl/\(AppVersion.current)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        // A real signature is under 100 bytes; refuse anything large.
        guard (response as? HTTPURLResponse)?.statusCode == 200, data.count < 1024,
              let text = String(data: data, encoding: .utf8) else { throw UpdateError.server(0) }
        return text
    }

    /// Downloads the disk image into the work directory, reporting progress to the window.
    private func beginDownload(_ url: URL) {
        try? FileManager.default.createDirectory(at: workDirectory, withIntermediateDirectories: true)
        let destination = workDirectory.appendingPathComponent("Remote-Control-\(update.version).dmg")

        let task = URLSession.shared.downloadTask(with: url) { [weak self] location, response, error in
            // Move the file before this handler returns; URLSession deletes it afterwards.
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            var outcome: Result<URL, Error>
            if let error {
                outcome = .failure(error)
            } else if let location, status == 200 || status == 0 {
                do {
                    try FileManager.default.moveItem(at: location, to: destination)
                    outcome = .success(destination)
                } catch {
                    outcome = .failure(error)
                }
            } else {
                outcome = .failure(UpdateError.server(status))
            }
            let result = outcome
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.downloadFinished(result) } }
        }
        observation = task.progress.observe(\.fractionCompleted) { [weak self] value, _ in
            let fraction = value.fractionCompleted
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.progress.fraction = fraction } }
        }
        self.task = task
        task.resume()
    }

    /// Brings the progress window forward, e.g. when the user checks again mid-install.
    func bringToFront() {
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    private func cancel() {
        task?.cancel()
        finish()
        onCancel?()
    }

    private func downloadFinished(_ result: Result<URL, Error>) {
        observation = nil
        switch result {
        case .failure(let error):
            // A cancelled download was already cleaned up by `cancel()`.
            if (error as? URLError)?.code == .cancelled { return }
            fail(error)
        case .success(let dmg):
            let versionText = update.version.description
            progress.message = String(localized: "Installing Remote Control \(versionText)…")
            progress.fraction = nil
            progress.canCancel = false
            let target = Bundle.main.bundleURL
            let bundleID = Bundle.main.bundleIdentifier ?? ""
            let version = update.version
            let work = workDirectory
            let signature = signature
            // Verifying, mounting and copying block, so they run off the main actor.
            Task.detached {
                do {
                    let staged = try Self.stage(dmg: dmg, work: work, version: version, bundleID: bundleID,
                                                target: target, signature: signature)
                    await MainActor.run { self.relaunch(replacing: target, with: staged) }
                } catch {
                    await MainActor.run { self.fail(error) }
                }
            }
        }
    }

    /// Mounts the image, checks the app inside and copies it next to the
    /// running app (same volume, so the final swap is a quick rename).
    nonisolated private static func stage(dmg: URL, work: URL, version: AppVersion,
                                          bundleID: String, target: URL, signature: String) throws -> URL {
        // Before anything opens the image: it must carry a valid signature from our key.
        guard UpdateSigning.verify(file: dmg, version: version.description, signature: signature) else {
            throw UpdateError.invalidDownload(String(localized: "The update's signature doesn't match, so it wasn't installed."))
        }
        let mountPoint = work.appendingPathComponent("mount", isDirectory: true)
        try FileManager.default.createDirectory(at: mountPoint, withIntermediateDirectories: true)
        try run("/usr/bin/hdiutil", ["attach", dmg.path, "-nobrowse", "-readonly", "-noautoopen", "-mountpoint", mountPoint.path])
        defer { _ = try? run("/usr/bin/hdiutil", ["detach", mountPoint.path, "-force"]) }

        let apps = (try FileManager.default.contentsOfDirectory(at: mountPoint, includingPropertiesForKeys: nil))
            .filter { $0.pathExtension == "app" }
        // The image must hold this same app (bundle ID), at exactly the advertised version, with an
        // intact code signature. The Ed25519 check above is the real gate; these catch mix-ups.
        guard let app = apps.first, let bundle = Bundle(url: app), bundle.bundleIdentifier == bundleID else {
            throw UpdateError.invalidDownload(String(localized: "The downloaded disk image doesn't contain Remote Control."))
        }
        let found = AppVersion(bundle.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")
        guard let found, found == version else {
            let foundVersion = found?.description ?? String(localized: "unknown")
            let expected = version.description
            throw UpdateError.invalidDownload(String(localized: "The downloaded app is version \(foundVersion), not \(expected)."))
        }
        do {
            try run("/usr/bin/codesign", ["--verify", "--strict", app.path])
        } catch {
            throw UpdateError.invalidDownload(String(localized: "The downloaded app's code signature isn't valid."))
        }

        // A hidden sibling of the installed app; ditto keeps the bundle's permissions and extended attributes.
        let staged = target.deletingLastPathComponent()
            .appendingPathComponent(".\(target.deletingPathExtension().lastPathComponent)-update.app")
        try? FileManager.default.removeItem(at: staged)
        try run("/usr/bin/ditto", [app.path, staged.path])
        return staged
    }

    /// Hands the swap to a small script that waits for Remote Control to quit.
    private func relaunch(replacing target: URL, with staged: URL) {
        let script = workDirectory.appendingPathComponent("install.sh")
        do {
            try Self.installScript.write(to: script, atomically: true, encoding: .utf8)
            let helper = Process()
            helper.executableURL = URL(fileURLWithPath: "/bin/sh")
            helper.arguments = [script.path, String(ProcessInfo.processInfo.processIdentifier), target.path, staged.path]
            try helper.run()
        } catch {
            let reason = error.localizedDescription
            fail(UpdateError.installFailed(String(localized: "Couldn't start the installer: \(reason)")))
            return
        }
        progress.message = String(localized: "Restarting Remote Control…")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            NSApp.terminate(nil)
        }
    }

    /// Arguments: the app's PID, the installed app path, the staged app path. Waits up to five minutes
    /// for the app to quit, swaps the bundles keeping a backup until the swap succeeds, re-registers the
    /// app and its extensions with Launch Services, and relaunches it.
    private static let installScript = """
    #!/bin/sh
    # Replaces Remote Control.app once the running copy has quit, then relaunches it.
    PID="$1"; TARGET="$2"; STAGED="$3"
    [ -n "$PID" ] && [ -d "$TARGET" ] && [ -d "$STAGED" ] || exit 1
    waited=0
    while kill -0 "$PID" 2>/dev/null; do
      waited=$((waited + 1))
      if [ "$waited" -gt 600 ]; then rm -rf "${STAGED:?}"; exit 1; fi
      sleep 0.5
    done
    BACKUP="${TARGET:?}.previous"
    rm -rf "$BACKUP"
    if mv "$TARGET" "$BACKUP" && mv "$STAGED" "$TARGET"; then
      rm -rf "$BACKUP"
    else
      [ -d "$TARGET" ] || mv "$BACKUP" "$TARGET"
      rm -rf "${STAGED:?}"
    fi
    /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$TARGET" >/dev/null 2>&1
    for extension in "$TARGET"/Contents/PlugIns/*.appex; do pluginkit -a "$extension" >/dev/null 2>&1; done
    open "$TARGET"
    """

    /// Runs a command-line tool to completion, throwing if it exits non-zero. Output is discarded.
    nonisolated private static func run(_ tool: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let name = URL(fileURLWithPath: tool).lastPathComponent
            let status = Int(process.terminationStatus)
            throw UpdateError.installFailed(String(localized: "\(name) failed (\(status))."))
        }
    }

    /// Closes the window, removes the work directory and reports the error.
    private func fail(_ error: Error) {
        finish()
        onFailure?(error)
    }

    /// Closes the window and removes downloaded files.
    private func finish() {
        observation = nil
        window?.close()
        window = nil
        try? FileManager.default.removeItem(at: workDirectory)
    }

    // MARK: Window

    /// A small titled window with no close button; the only way out is Cancel (while downloading).
    private func showWindow() {
        let view = UpdateProgressView(progress: progress) { [weak self] in self?.cancel() }
        let hosting = NSHostingController(rootView: view)
        hosting.sizingOptions = [.preferredContentSize]
        let window = NSWindow(contentViewController: hosting)
        window.title = String(localized: "Updating Remote Control")
        window.styleMask = [.titled]
        window.isReleasedWhenClosed = false
        window.center()
        self.window = window
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }
}

/// The progress window's content: app icon, status message, progress bar and Cancel.
private struct UpdateProgressView: View {
    let progress: InstallProgress
    let cancel: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 56, height: 56)
            VStack(alignment: .leading, spacing: 12) {
                Text(progress.message)
                    .font(.headline)
                if let fraction = progress.fraction {
                    ProgressView(value: fraction)
                } else {
                    ProgressView()
                        .progressViewStyle(.linear)
                }
                HStack {
                    Spacer()
                    Button("Cancel", action: cancel)
                        .keyboardShortcut(.cancelAction)
                        .disabled(!progress.canCancel)
                }
            }
        }
        .padding(20)
        .frame(width: 400)
    }
}
