//
//  FileTransferView.swift
//  Remote Control
//
//  Copyright © 2026 Advandz Technologies, LLC.
//

import SwiftUI
import UniformTypeIdentifiers

// MARK: - Model

/// Where a file pane browses: this Mac or a remote machine over SFTP.
enum PaneSource: Hashable {
    case local
    case remote(UUID)
}

/// State of one file browser pane: its location, listing, selection and load status.
@MainActor
@Observable
final class FilePane {
    var source: PaneSource
    /// Current folder. Empty for a remote pane until the first listing reports the remote home folder.
    var path: String = ""
    var items: [FileItem] = []
    /// Selected items, by full path.
    var selection = Set<String>()
    var loading = false
    var error: String?

    init(source: PaneSource) {
        self.source = source
        if source == .local { path = FileManager.default.homeDirectoryForCurrentUser.path }
    }

    /// The remote machine this pane browses, or `nil` for this Mac.
    func machine(_ store: MachineStore) -> Machine? {
        if case .remote(let id) = source { return store.machine(id) }
        return nil
    }

    /// Lists `newPath` (or the current folder) and, on success, makes it the current folder.
    func load(_ store: MachineStore, path newPath: String? = nil) async {
        loading = true
        error = nil
        defer { loading = false }
        switch source {
        case .local:
            let p = newPath ?? path
            do {
                items = try FileTransferService.listLocal(p)
                path = p
                selection.removeAll()
            } catch {
                self.error = error.localizedDescription
            }
        case .remote:
            guard let m = machine(store) else {
                error = String(localized: "Unknown computer")
                return
            }
            guard m.canSSH else {
                error = String(localized: "SSH (Remote Login) is not enabled on \(m.displayName).")
                items = []
                return
            }
            do {
                // A nil path lets the server start in the user's home folder.
                let r = try await FileTransferService.listRemote(m, path: newPath ?? (path.isEmpty ? nil : path))
                path = r.path
                items = r.items
                selection.removeAll()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    /// Selected paths in listing order.
    var selectedPaths: [String] { items.filter { selection.contains($0.path) }.map(\.path) }
}

/// One copy operation shown in the transfer log under the browser.
struct TransferJob: Identifiable {
    let id = UUID()
    var title: String
    var running = true
    var error: String?
    var log = ""
}

// MARK: - File transfer window

/// File transfer window: a two-pane browser for copying between any two computers, plus a mode
/// that copies the same files to every selected computer.
struct FileTransferView: View {
    @Environment(MachineStore.self) private var store
    var ids: [UUID]
    @State private var left = FilePane(source: .local)
    @State private var right = FilePane(source: .local)
    @State private var jobs: [TransferJob] = []
    /// 0 = two-pane browser, 1 = copy to all selected computers.
    @State private var mode = 0
    @State private var distributeFiles: [URL] = []
    @State private var distributeDest = "Desktop"
    @State private var distributeRun: BatchRun?
    @State private var showImporter = false

    var body: some View {
        VStack(spacing: 0) {
            if ids.count > 1 {
                Picker("", selection: $mode) {
                    Text("Browse").tag(0)
                    Text("Copy to \(ids.count) Computers").tag(1)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 320)
                .padding(.top, 12)
            }
            if mode == 0 { browser } else { distributor }
        }
        .navigationTitle("File Transfer")
        .task {
            // Start as This Mac on the left and the first selected computer on the right.
            if let first = ids.first { right.source = .remote(first) }
            await left.load(store)
            await right.load(store)
        }
    }

    // MARK: - Dual-pane browser

    private var browser: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                PaneView(pane: left, machines: candidateMachines) { urls in await upload(urls, into: left) }
                GlassEffectContainer(spacing: 10) {
                    VStack(spacing: 12) {
                        Button { Task { await transfer(from: left, to: right) } } label: {
                            Image(systemName: "arrow.right")
                        }
                            .help("Copy selected items to the right")
                            .disabled(left.selection.isEmpty || right.loading)
                        Button { Task { await transfer(from: right, to: left) } } label: {
                            Image(systemName: "arrow.left")
                        }
                            .help("Copy selected items to the left")
                            .disabled(right.selection.isEmpty || left.loading)
                    }
                    .buttonStyle(.glass)
                    .controlSize(.large)
                }
                .padding(.horizontal, 10)
                PaneView(pane: right, machines: candidateMachines) { urls in await upload(urls, into: right) }
            }
            .padding(12)
            if !jobs.isEmpty {
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(jobs.reversed()) { j in
                            HStack {
                                if j.running {
                                    ProgressView().controlSize(.small)
                                } else if j.error != nil {
                                    Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
                                } else {
                                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                                }
                                Text(j.title).lineLimit(1)
                                Spacer()
                                if let e = j.error { Text(e).font(.caption).foregroundStyle(.red).lineLimit(2) }
                            }
                            .font(.callout)
                        }
                    }
                    .padding(12)
                }
                .frame(height: 110)
            }
        }
    }

    /// Machines offered in the pane pickers: the selected ones first, then any other SSH-capable machine.
    private var candidateMachines: [Machine] {
        let preferred = store.machines(ids)
        let others = store.machines.filter { $0.canSSH && !ids.contains($0.id) }
        return preferred + others
    }

    /// Copies the source pane's selection into the destination pane's folder, picking the copy method by
    /// which side is local or remote, then logs the job and refreshes the destination.
    private func transfer(from src: FilePane, to dst: FilePane) async {
        let paths = src.selectedPaths
        guard !paths.isEmpty else { return }
        let name = paths.count == 1 ? (paths[0] as NSString).lastPathComponent : String(localized: "\(paths.count) items")
        let srcM = src.machine(store), dstM = dst.machine(store)
        let title =
            "\(name): \(srcM?.displayName ?? String(localized: "This Mac")) → \(dstM?.displayName ?? String(localized: "This Mac"))"
        var job = TransferJob(title: title)
        jobs.append(job)
        do {
            switch (srcM, dstM) {
            case (nil, nil):
                for p in paths {
                    let dest = URL(fileURLWithPath: dst.path).appendingPathComponent((p as NSString).lastPathComponent)
                    try FileManager.default.copyItem(atPath: p, toPath: dest.path)
                }
            case (nil, let d?):
                try await FileTransferService.upload(paths, to: d, remoteDir: dst.path)
            case (let s?, nil):
                try await FileTransferService.download(paths, from: s, localDir: dst.path)
            case (let s?, let d?):
                try await FileTransferService.copyBetween(paths, from: s, to: d, remoteDir: dst.path)
            }
        } catch {
            job.error = error.localizedDescription
        }
        job.running = false
        // `job` is a value copy; write it back so the log shows the final state.
        if let i = jobs.firstIndex(where: { $0.id == job.id }) { jobs[i] = job }
        await dst.load(store)
    }

    /// Copies files dropped from Finder into a pane's current folder.
    private func upload(_ urls: [URL], into pane: FilePane) async {
        var job = TransferJob(
            title: String(localized: "\(urls.count) item(s) → \(pane.machine(store)?.displayName ?? String(localized: "This Mac"))")
        )
        jobs.append(job)
        do {
            if let m = pane.machine(store) {
                try await FileTransferService.upload(urls.map(\.path), to: m, remoteDir: pane.path)
            } else {
                for u in urls {
                    try FileManager.default.copyItem(
                        at: u,
                        to: URL(fileURLWithPath: pane.path).appendingPathComponent(u.lastPathComponent)
                    )
                }
            }
        } catch {
            job.error = error.localizedDescription
        }
        job.running = false
        if let i = jobs.firstIndex(where: { $0.id == job.id }) { jobs[i] = job }
        await pane.load(store)
    }

    // MARK: - Distribute to many

    /// Pick files and a destination folder, then copy them to every selected computer at once.
    private var distributor: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 14) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Items to copy").font(.headline)
                    VStack(alignment: .leading, spacing: 4) {
                        if distributeFiles.isEmpty {
                            Label("Drop files here or choose…", systemImage: "tray.and.arrow.down")
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, minHeight: 90)
                        } else {
                            ForEach(distributeFiles, id: \.self) { u in
                                HStack {
                                    Image(nsImage: NSWorkspace.shared.icon(forFile: u.path))
                                        .resizable()
                                        .frame(width: 18, height: 18)
                                    Text(u.lastPathComponent)
                                    Spacer()
                                    Button { distributeFiles.removeAll { $0 == u } } label: {
                                        Image(systemName: "xmark.circle.fill")
                                    }
                                    .buttonStyle(.plain)
                                    .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    .padding(12)
                    .glassEffect(.regular, in: .rect(cornerRadius: 14))
                    .dropDestination(for: URL.self) { urls, _ in
                        distributeFiles += urls.filter { $0.isFileURL }
                        return true
                    }
                    Button("Choose…") { showImporter = true }.buttonStyle(.glass)
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text("Destination folder").font(.headline)
                    TextField("Path on each computer", text: $distributeDest).textFieldStyle(.roundedBorder)
                    Text("Relative paths start in the user's home folder. On Windows use forward slashes, e.g. /C:/Users/Public.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    HStack {
                        Spacer()
                        Button { distribute() } label: { Label("Copy", systemImage: "square.and.arrow.up.on.square") }
                            .buttonStyle(.glassProminent)
                            .controlSize(.large)
                            .disabled(distributeFiles.isEmpty || distributeRun?.isRunning == true)
                    }
                }
                .frame(width: 320)
            }
            .padding(18)
            ScrollView {
                LazyVStack(spacing: 10) {
                    ForEach(distributeRun?.results ?? store.machines(ids).map { BatchRun.HostResult(machine: $0) }) { r in
                        ResultRow(result: r, expanded: .constant(false))
                    }
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 18)
            }
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { distributeFiles += urls }
        }
    }

    /// Uploads the chosen files to every selected machine in parallel, one result row per machine.
    private func distribute() {
        let run = BatchRun(title: "Copy", machines: store.machines(ids))
        distributeRun = run
        let files = distributeFiles.map(\.path)
        let dest = distributeDest
        run.startCustom(concurrency: 6) { m, output in
            guard m.canSSH else { throw FileTransferError.failed(String(localized: "SSH is not enabled on this computer")) }
            // The leading "-" tells sftp to ignore the error when the folder already exists.
            _ = await FileTransferService.sftp(m, commands: ["-mkdir \(FileTransferService.quote(dest))"], timeout: 30)
            try await FileTransferService.upload(files, to: m, remoteDir: dest, onOutput: output)
        }
    }
}

// MARK: - Pane

/// One side of the browser: location picker, path bar, file table and drop target.
struct PaneView: View {
    @Environment(MachineStore.self) private var store
    var pane: FilePane
    var machines: [Machine]
    /// Called with files dropped from Finder onto the table.
    var onDropURLs: ([URL]) async -> Void
    @State private var newFolder = ""
    @State private var showNewFolder = false

    var body: some View {
        @Bindable var pane = pane
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Picker("", selection: $pane.source) {
                    Label("This Mac", systemImage: "laptopcomputer").tag(PaneSource.local)
                    Divider()
                    ForEach(machines) { m in
                        Label(m.displayName, systemImage: m.os.symbol).tag(PaneSource.remote(m.id))
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 220)
                // Switching computers starts over at home: local home, or empty so the remote picks its own.
                .onChange(of: pane.source) { _, s in
                    pane.path = s == .local ? FileManager.default.homeDirectoryForCurrentUser.path : ""
                    Task { await pane.load(store) }
                }
                Button { Task { await pane.load(store, path: FileTransferService.parent(pane.path)) } } label: {
                    Image(systemName: "chevron.up")
                }
                    .help("Enclosing folder")
                TextField("Path", text: $pane.path)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { Task { await pane.load(store, path: pane.path) } }
                Button { Task { await pane.load(store) } } label: { Image(systemName: "arrow.clockwise") }
                Menu {
                    Button("New Folder…") { showNewFolder = true }
                    Button("Delete", role: .destructive) { Task { await deleteSelected() } }
                        .disabled(pane.selection.isEmpty)
                } label: { Image(systemName: "ellipsis.circle") }
                .menuIndicator(.hidden)
                .fixedSize()
            }
            .buttonStyle(.glass)

            Table(pane.items, selection: $pane.selection) {
                TableColumn("Name") { (f: FileItem) in
                    Label {
                        Text(f.name)
                    } icon: {
                        Image(systemName: f.isDirectory ? "folder.fill" : "doc")
                            .foregroundStyle(f.isDirectory ? Color.accentColor : .secondary)
                    }
                }
                TableColumn("Size") { (f: FileItem) in
                    Text(f.isDirectory ? "—" : ByteCountFormatter.string(fromByteCount: f.size, countStyle: .file))
                        .foregroundStyle(.secondary)
                }
                .width(80)
                TableColumn("Modified") { (f: FileItem) in Text(f.modified).foregroundStyle(.secondary) }
                    .width(min: 90, ideal: 130)
            }
            .contextMenu(forSelectionType: String.self) { _ in
                Button("Delete", role: .destructive) { Task { await deleteSelected() } }
            } primaryAction: { paths in
                // Double-click opens a folder; files have no default action.
                if let p = paths.first, let item = pane.items.first(where: { $0.path == p }), item.isDirectory {
                    Task { await pane.load(store, path: item.path) }
                }
            }
            .overlay {
                if pane.loading {
                    ProgressView()
                        .padding(18)
                        .glassEffect(.regular, in: .rect(cornerRadius: 14))
                } else if let e = pane.error {
                    VStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle").font(.title2).foregroundStyle(.orange)
                        Text(e).font(.callout).multilineTextAlignment(.center)
                        if let m = pane.machine(store) {
                            Text("Store SSH credentials for \(m.displayName) in the inspector, or set up key-based login.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                        }
                    }
                    .padding(18)
                    .frame(maxWidth: 360)
                    .glassEffect(.regular, in: .rect(cornerRadius: 16))
                }
            }
            .dropDestination(for: URL.self) { urls, _ in
                let files = urls.filter(\.isFileURL)
                guard !files.isEmpty else { return false }
                Task { await onDropURLs(files) }
                return true
            }
        }
        .padding(10)
        .glassEffect(.regular, in: .rect(cornerRadius: 18))
        .alert("New Folder", isPresented: $showNewFolder) {
            TextField("Name", text: $newFolder)
            Button("Create") { Task { await createFolder() } }
            Button("Cancel", role: .cancel) {}
        }
    }

    /// Creates the folder named in the New Folder alert inside the current folder.
    private func createFolder() async {
        guard !newFolder.isEmpty else { return }
        let path = FileTransferService.join(pane.path, newFolder)
        newFolder = ""
        do {
            if let m = pane.machine(store) {
                try await FileTransferService.makeDirectory(m, path: path)
            } else {
                try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: false)
            }
        } catch {
            pane.error = error.localizedDescription
        }
        await pane.load(store)
    }

    /// Asks for confirmation, then deletes the selection: locally to the Trash, remotely for good.
    private func deleteSelected() async {
        let items = pane.items.filter { pane.selection.contains($0.path) }
        let alert = NSAlert()
        alert.messageText = items.count == 1 ? String(localized: "Delete 1 item?") : String(localized: "Delete \(items.count) items?")
        alert.informativeText = pane.source == .local
            ? String(localized: "Items will be moved to the Trash.")
            : String(localized: "Remote items are deleted permanently. Only empty folders can be removed.")
        alert.addButton(withTitle: String(localized: "Delete"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        for item in items {
            do {
                if let m = pane.machine(store) {
                    try await FileTransferService.delete(m, item: item)
                } else {
                    try FileManager.default.trashItem(at: URL(fileURLWithPath: item.path), resultingItemURL: nil)
                }
            } catch {
                pane.error = error.localizedDescription
            }
        }
        await pane.load(store)
    }
}
