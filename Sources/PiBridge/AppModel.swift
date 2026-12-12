import AppKit
import Foundation
import Observation
import UniformTypeIdentifiers

@MainActor
@Observable
final class AppModel {
    // Connection settings (remembered between launches)
    var host: String { didSet { save() } }
    var user: String { didSet { save() } }
    var port: String { didSet { save() } }
    var keyPath: String { didSet { save() } }
    private(set) var recents: [SSHTarget] = []
    private(set) var availableKeys: [String] = []

    private(set) var status: ConnectionStatus = .disconnected
    private(set) var client: SSHClient?
    private(set) var remoteHome = "/"
    var notice: String?               // short message under the connection bar

    let local = PaneState(side: .local, path: NSHomeDirectory())
    let remote = PaneState(side: .remote, path: "/")
    private(set) var transfers: [Transfer] = []
    var pendingAction: PendingAction?

    private let defaults = UserDefaults.standard

    init() {
        host = defaults.string(forKey: "host") ?? "pifi.local"
        user = defaults.string(forKey: "user") ?? "corey"
        port = defaults.string(forKey: "port") ?? "22"
        keyPath = defaults.string(forKey: "keyPath") ?? ""
        if let data = defaults.data(forKey: "recents"),
           let saved = try? JSONDecoder().decode([SSHTarget].self, from: data) {
            recents = saved
        }
        refreshKeys()
        if keyPath.isEmpty, let first = availableKeys.first { keyPath = first }
    }

    private func save() {
        defaults.set(host, forKey: "host")
        defaults.set(user, forKey: "user")
        defaults.set(port, forKey: "port")
        defaults.set(keyPath, forKey: "keyPath")
    }

    var isConnected: Bool { if case .connected = status { return true } else { return false } }
    var isBusyConnecting: Bool { status == .connecting }

    var remoteTitle: String {
        if case .connected(let hostname) = status { return hostname }
        return "Raspberry Pi"
    }

    var target: SSHTarget {
        SSHTarget(host: host.trimmingCharacters(in: .whitespaces),
                  user: user.trimmingCharacters(in: .whitespaces),
                  port: Int(port) ?? 22,
                  keyPath: keyPath)
    }

    // MARK: Connecting

    func connect() async {
        guard !target.host.isEmpty else { notice = "Type the Pi's address first."; return }
        status = .connecting
        notice = nil
        let newClient = SSHClient(target: target)
        do {
            let info = try await newClient.connect()
            client = newClient
            remoteHome = info.home
            status = .connected(hostname: info.hostname)
            if !newClient.remoteHasRsync {
                notice = "This Pi has no rsync, so transfers use scp (no progress bars). On the Pi: sudo apt install rsync"
            } else if SSHClient.localRsync == nil {
                notice = "Transfers use scp because Homebrew's rsync isn't installed (brew install rsync adds progress bars)."
            }
            remember(target)
            remote.history = []
            await loadRemote(info.home)
        } catch let error as SSHError {
            status = .failed(error.message, error.kind)
        } catch {
            status = .failed(error.localizedDescription, .other)
        }
    }

    func disconnect() async {
        if let client { await client.disconnect() }
        client = nil
        status = .disconnected
        remote.items = []
        remote.selection = []
        remote.error = nil
        notice = nil
    }

    private func remember(_ t: SSHTarget) {
        recents.removeAll { $0.host == t.host && $0.user == t.user && $0.port == t.port }
        recents.insert(t, at: 0)
        recents = Array(recents.prefix(8))
        if let data = try? JSONEncoder().encode(recents) { defaults.set(data, forKey: "recents") }
    }

    func use(_ t: SSHTarget) {
        host = t.host
        user = t.user
        port = String(t.port)
        keyPath = t.keyPath
    }

    // MARK: SSH keys

    var sshFolder: URL { URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".ssh") }

    /// Private keys in ~/.ssh (files that have a matching .pub).
    func refreshKeys() {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: sshFolder.path)) ?? []
        availableKeys = files
            .filter { $0.hasSuffix(".pub") }
            .map { sshFolder.appendingPathComponent(String($0.dropLast(4))).path }
            .filter { FileManager.default.fileExists(atPath: $0) }
            .sorted()
    }

    /// The key whose public half gets installed on a Pi.
    private var keyToInstall: String {
        keyPath.isEmpty ? sshFolder.appendingPathComponent("id_ed25519").path : keyPath
    }

    /// Opens Terminal running ssh-copy-id, where the person types the Pi's password once.
    func installKey() {
        let key = keyToInstall
        guard FileManager.default.fileExists(atPath: key + ".pub") else {
            notice = "There's no key to install yet. Use Keys → Create a New Key first."
            return
        }
        let t = target
        let script = """
        #!/bin/bash
        clear
        echo "PiBridge: installing your SSH key on \(t.label)"
        echo "Type the Pi's password when it asks (nothing shows while you type)."
        echo
        if ssh-copy-id -i \(Shell.quote(key + ".pub")) -p \(t.port) -o StrictHostKeyChecking=accept-new \(Shell.quote(t.destination)); then
          echo; echo "Done. Close this window and click Connect in PiBridge."
        else
          echo; echo "That didn't work. Check the address, user name and password, then try again."
        fi
        """
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("PiBridge Install Key.command")
        do {
            try script.write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
            NSWorkspace.shared.open(url)
            notice = "Finish in the Terminal window that opened, then click Connect."
        } catch {
            notice = "Couldn't open Terminal: \(error.localizedDescription)"
        }
    }

    func createKey() async {
        let path = sshFolder.appendingPathComponent("id_ed25519").path
        if FileManager.default.fileExists(atPath: path) {
            keyPath = path
            notice = "You already have a key (id_ed25519); it's selected."
            return
        }
        try? FileManager.default.createDirectory(at: sshFolder, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        let result = await Shell.run("/usr/bin/ssh-keygen",
                                     ["-q", "-t", "ed25519", "-N", "", "-C", "PiBridge on \(Host.current().localizedName ?? "Mac")", "-f", path])
        refreshKeys()
        if result.status == 0 {
            keyPath = path
            notice = "Created a new key. Now use Keys → Install My Key on This Pi."
        } else {
            notice = "Couldn't create a key: \(result.lastErrorLine)"
        }
    }

    func forgetHostKey() async {
        let t = target
        var names = [t.host]
        if t.port != 22 { names.append("[\(t.host)]:\(t.port)") }
        for name in names { _ = await Shell.run("/usr/bin/ssh-keygen", ["-R", name]) }
        notice = "Forgot the old host key for \(t.host). Click Connect to trust the Pi again."
        if case .failed = status { status = .disconnected }
    }

    func chooseKeyFile() {
        let panel = NSOpenPanel()
        panel.directoryURL = sshFolder
        panel.showsHiddenFiles = true
        panel.message = "Choose your private SSH key (the file without .pub)"
        if panel.runModal() == .OK, let url = panel.url { keyPath = url.path }
    }

    // MARK: Browsing

    func load(_ pane: PaneState, _ path: String? = nil, recordHistory: Bool = true) async {
        switch pane.side {
        case .local: loadLocal(path ?? pane.path, recordHistory: recordHistory)
        case .remote: await loadRemote(path ?? pane.path, recordHistory: recordHistory)
        }
    }

    func loadLocal(_ path: String, recordHistory: Bool = true) {
        do {
            let items = try LocalFS.list(path, showHidden: local.showHidden)
            if recordHistory, path != local.path { local.history.append(local.path) }
            local.path = path
            local.items = items
            local.selection = local.selection.filter { id in items.contains { $0.id == id } }
            local.error = nil
        } catch {
            local.error = error.localizedDescription
        }
    }

    func loadRemote(_ path: String, recordHistory: Bool = true) async {
        guard let client else { return }
        remote.isLoading = true
        defer { remote.isLoading = false }
        do {
            let (folder, items) = try await client.list(path, showHidden: remote.showHidden)
            if recordHistory, folder != remote.path, !remote.items.isEmpty || remote.path != "/" {
                remote.history.append(remote.path)
            }
            remote.path = folder
            remote.items = items
            remote.selection = remote.selection.filter { id in items.contains { $0.id == id } }
            remote.error = nil
        } catch let error as SSHError where error.kind != .other {
            // The connection itself broke (Pi switched off, key removed...): show it at the top.
            status = .failed(error.message, error.kind)
            self.client = nil
        } catch {
            remote.error = error.localizedDescription
        }
    }

    func open(_ item: FileItem, in pane: PaneState) async {
        if item.isDirectory {
            await load(pane, item.path)
        } else if pane.side == .local {
            NSWorkspace.shared.open(URL(fileURLWithPath: item.path))
        } else {
            download([item.path])
        }
    }

    func goBack(_ pane: PaneState) async {
        guard let previous = pane.history.popLast() else { return }
        await load(pane, previous, recordHistory: false)
    }

    func goUp(_ pane: PaneState) async { await load(pane, pane.parent) }

    func goHome(_ pane: PaneState) async {
        await load(pane, pane.side == .local ? NSHomeDirectory() : remoteHome)
    }

    func places(for side: Side) -> [(String, String)] {
        switch side {
        case .local:
            let home = NSHomeDirectory()
            var list = [("Home", home), ("Desktop", home + "/Desktop"),
                        ("Documents", home + "/Documents"), ("Downloads", home + "/Downloads")]
            let volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil,
                                                                 options: [.skipHiddenVolumes]) ?? []
            list += volumes.filter { $0.path.hasPrefix("/Volumes/") }.map { ($0.lastPathComponent, $0.path) }
            return list
        case .remote:
            return [("Home", remoteHome), ("Root /", "/"), ("/mnt", "/mnt"), ("/media", "/media"), ("/srv", "/srv")]
        }
    }

    // MARK: Transfers

    /// Mac → Pi, into the folder the Pi pane is showing.
    func upload(_ localPaths: [String]) {
        guard isConnected else { notice = "Connect to a Pi first."; return }
        let destination = remote.path
        confirmReplacing(localPaths, existing: remote.items, place: "on the Pi") {
            self.startTransfer(.upload, sources: localPaths, to: destination)
        }
    }

    /// Pi → Mac, into the folder the Mac pane is showing.
    func download(_ remotePaths: [String]) {
        guard isConnected else { return }
        let destination = local.path
        confirmReplacing(remotePaths, existing: local.items, place: "on this Mac") {
            self.startTransfer(.download, sources: remotePaths, to: destination)
        }
    }

    func uploadSelection() { upload(local.selectedItems.map(\.path)) }
    func downloadSelection() { download(remote.selectedItems.map(\.path)) }

    private func confirmReplacing(_ sources: [String], existing: [FileItem], place: String, then go: @escaping () -> Void) {
        let names = Set(existing.map(\.name))
        let clashes = sources.map { ($0 as NSString).lastPathComponent }.filter(names.contains)
        guard !clashes.isEmpty else { go(); return }
        let list = clashes.prefix(6).joined(separator: "\n") + (clashes.count > 6 ? "\n…and \(clashes.count - 6) more" : "")
        pendingAction = PendingAction(
            title: clashes.count == 1 ? "Replace “\(clashes[0])” \(place)?" : "Replace \(clashes.count) items \(place)?",
            message: "These already exist there and will be overwritten:\n\(list)",
            confirmTitle: "Replace", destructive: true, action: go)
    }

    private func startTransfer(_ direction: Transfer.Direction, sources: [String], to destination: String) {
        guard let client, !sources.isEmpty else { return }
        let transfer = Transfer(direction: direction,
                                names: sources.map { ($0 as NSString).lastPathComponent },
                                destination: destination)
        transfers.insert(transfer, at: 0)
        Task {
            do {
                try await client.transfer(sources: sources, to: destination, upload: direction == .upload,
                                          handle: transfer.handle) { fraction, detail in
                    Task { @MainActor in
                        if let fraction { transfer.fraction = fraction }
                        transfer.detail = detail
                    }
                }
                transfer.fraction = 1
                transfer.state = .done
            } catch {
                transfer.state = transfer.handle.isCancelled ? .cancelled : .failed(error.localizedDescription)
            }
            // Show the new files if that folder is on screen.
            if direction == .upload, remote.path == destination { await loadRemote(destination, recordHistory: false) }
            if direction == .download, local.path == destination { loadLocal(destination, recordHistory: false) }
        }
    }

    func clearFinished() { transfers.removeAll { $0.state != .running } }

    // MARK: Drag and drop

    func dragProvider(for item: FileItem, side: Side) -> NSItemProvider {
        switch side {
        case .local:
            return NSItemProvider(contentsOf: URL(fileURLWithPath: item.path)) ?? NSItemProvider()
        case .remote:
            let provider = NSItemProvider()
            let data = Data(item.path.utf8)
            provider.registerDataRepresentation(forTypeIdentifier: UTType.piBridgeRemoteItem.identifier,
                                                visibility: .ownProcess) { done in
                done(data, nil)
                return nil
            }
            provider.suggestedName = item.name
            return provider
        }
    }

    func handleDrop(_ providers: [NSItemProvider], on side: Side) -> Bool {
        switch side {
        case .remote:
            guard isConnected else { notice = "Connect to a Pi first, then drop files on its side."; return false }
            Task {
                let urls = await Self.fileURLs(from: providers)
                if !urls.isEmpty { upload(urls.map(\.path)) }
            }
        case .local:
            Task {
                let paths = await Self.remotePaths(from: providers)
                if !paths.isEmpty { download(paths) }
            }
        }
        return true
    }

    private static func fileURLs(from providers: [NSItemProvider]) async -> [URL] {
        var urls: [URL] = []
        for provider in providers where provider.canLoadObject(ofClass: NSURL.self) {
            let url: URL? = await withCheckedContinuation { continuation in
                _ = provider.loadObject(ofClass: NSURL.self) { object, _ in
                    continuation.resume(returning: (object as? NSURL) as URL?)
                }
            }
            if let url, url.isFileURL { urls.append(url) }
        }
        return urls
    }

    private static func remotePaths(from providers: [NSItemProvider]) async -> [String] {
        var paths: [String] = []
        let type = UTType.piBridgeRemoteItem.identifier
        for provider in providers where provider.hasItemConformingToTypeIdentifier(type) {
            let data: Data? = await withCheckedContinuation { continuation in
                _ = provider.loadDataRepresentation(forTypeIdentifier: type) { data, _ in
                    continuation.resume(returning: data)
                }
            }
            if let data { paths.append(String(decoding: data, as: UTF8.self)) }
        }
        return paths
    }

    // MARK: File operations

    func askToDelete(_ items: [FileItem], in pane: PaneState) {
        guard !items.isEmpty else { return }
        let what = items.count == 1 ? "“\(items[0].name)”" : "\(items.count) items"
        if pane.side == .local {
            pendingAction = PendingAction(title: "Move \(what) to the Trash?", message: "You can put them back from the Trash.",
                                          confirmTitle: "Move to Trash", destructive: true) {
                for item in items {
                    try? FileManager.default.trashItem(at: URL(fileURLWithPath: item.path), resultingItemURL: nil)
                }
                self.loadLocal(self.local.path, recordHistory: false)
            }
        } else {
            pendingAction = PendingAction(title: "Delete \(what) from the Pi?",
                                          message: "The Pi has no Trash: this can't be undone.",
                                          confirmTitle: "Delete", destructive: true) {
                Task {
                    do { try await self.client?.remove(items.map(\.path)) } catch { self.remote.error = error.localizedDescription }
                    await self.loadRemote(self.remote.path, recordHistory: false)
                }
            }
        }
    }

    func makeFolder(named name: String, in pane: PaneState) async {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, !name.contains("/") else { return }
        let path = pane.child(named: name)
        do {
            if pane.side == .local {
                try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: false)
            } else {
                try await client?.makeDirectory(path)
            }
            await load(pane, pane.path, recordHistory: false)
            pane.selection = [path]
        } catch {
            pane.error = error.localizedDescription
        }
    }

    func rename(_ item: FileItem, to newName: String, in pane: PaneState) async {
        let newName = newName.trimmingCharacters(in: .whitespaces)
        guard !newName.isEmpty, !newName.contains("/"), newName != item.name else { return }
        let path = pane.child(named: newName)
        do {
            if pane.side == .local {
                try FileManager.default.moveItem(atPath: item.path, toPath: path)
            } else {
                try await client?.rename(item.path, to: path)
            }
            await load(pane, pane.path, recordHistory: false)
            pane.selection = [path]
        } catch {
            pane.error = error.localizedDescription
        }
    }
}
