import Foundation

/// Where to connect: a Pi's address, the user on it, the port and the key to log in with.
struct SSHTarget: Codable, Hashable {
    var host: String
    var user: String
    var port: Int
    var keyPath: String   // empty = whatever ~/.ssh/config and the ssh agent provide

    var destination: String { user.isEmpty ? host : "\(user)@\(host)" }
    var label: String { port == 22 ? destination : "\(destination):\(port)" }
}

struct SSHError: LocalizedError {
    enum Kind { case needsKey, hostKeyChanged, unreachable, other }
    let message: String
    let kind: Kind

    var errorDescription: String? { message }

    /// Turns ssh's error text into something a person can act on.
    static func classify(_ result: CommandResult) -> SSHError {
        let text = result.stderr
        let last = result.lastErrorLine
        if text.contains("REMOTE HOST IDENTIFICATION HAS CHANGED") || text.contains("Host key verification failed") {
            return SSHError(message: "This Pi's identity changed since you last connected (usually because it was reinstalled). Forget its old host key, then connect again.",
                            kind: .hostKeyChanged)
        }
        if text.contains("Permission denied") {
            return SSHError(message: "The Pi didn't accept your key. Install your key on it once (you'll type the Pi's password in Terminal), then connect again.",
                            kind: .needsKey)
        }
        let unreachable = ["Could not resolve", "timed out", "No route to host", "Connection refused", "Host is down", "Network is unreachable"]
        if unreachable.contains(where: text.contains) {
            return SSHError(message: "Can't reach the Pi. Check the address and that it's switched on. (\(last))", kind: .unreachable)
        }
        return SSHError(message: last.isEmpty ? "The command failed." : last, kind: .other)
    }
}

/// Talks to a Pi using the Mac's own ssh, scp and rsync programs.
/// All commands share one SSH connection (ControlMaster), so browsing is quick.
final class SSHClient: @unchecked Sendable {
    let target: SSHTarget
    private(set) var remoteHasRsync = false

    init(target: SSHTarget) { self.target = target }

    struct Info {
        let home: String
        let hostname: String
    }

    /// The full rsync (Homebrew). macOS's built-in one can't report progress, so without it we use scp.
    static var localRsync: String? {
        if ProcessInfo.processInfo.environment["PIBRIDGE_FORCE_SCP"] != nil { return nil }
        return ["/opt/homebrew/bin/rsync", "/usr/local/bin/rsync"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    private var commonOptions: [String] {
        var options = [
            "-o", "BatchMode=yes",                  // never hang waiting for a password
            "-o", "ConnectTimeout=8",
            "-o", "StrictHostKeyChecking=accept-new", // trust a Pi the first time, like answering "yes"
            "-o", "ControlMaster=auto",
            "-o", "ControlPath=/tmp/pibridge-%C",
            "-o", "ControlPersist=600",
            "-o", "ServerAliveInterval=15",
        ]
        if !target.keyPath.isEmpty {
            options += ["-i", target.keyPath, "-o", "IdentitiesOnly=yes"]
        }
        return options
    }

    private var sshArguments: [String] { commonOptions + ["-p", String(target.port)] }
    private var scpArguments: [String] { commonOptions + ["-P", String(target.port)] }

    /// Runs a shell command on the Pi.
    func exec(_ command: String) async -> CommandResult {
        await Shell.run("/usr/bin/ssh", sshArguments + [target.destination, command])
    }

    private func run(_ command: String) async throws {
        let result = await exec(command)
        if result.status != 0 { throw SSHError.classify(result) }
    }

    func connect() async throws -> Info {
        let result = await exec(#"printf '%s\n' "$HOME"; uname -n; command -v rsync >/dev/null && echo yes || echo no"#)
        guard result.status == 0 else { throw SSHError.classify(result) }
        let lines = result.output.split(separator: "\n").map(String.init)
        guard lines.count >= 3 else {
            throw SSHError(message: "Unexpected reply from \(target.host).", kind: .other)
        }
        remoteHasRsync = lines[lines.count - 1] == "yes"
        return Info(home: lines[lines.count - 3], hostname: lines[lines.count - 2])
    }

    func disconnect() async {
        _ = await Shell.run("/usr/bin/ssh", sshArguments + ["-O", "exit", target.destination])
    }

    /// Lists a folder on the Pi. Returns the folder's real path and its contents.
    func list(_ path: String, showHidden: Bool) async throws -> (path: String, items: [FileItem]) {
        // One record per entry, NUL-terminated so any file name is safe:
        // type, type after following links, size, modified time, name.
        let command = "cd -- \(Shell.quote(path)) || exit 3; pwd; "
            + #"find . -mindepth 1 -maxdepth 1 -printf '%y\t%Y\t%s\t%T@\t%P\0'"#
        let result = await exec(command)
        let data = result.stdout
        guard result.status != 255, let newline = data.firstIndex(of: 0x0A) else {
            if result.status == 255 { throw SSHError.classify(result) }
            throw SSHError(message: result.lastErrorLine.isEmpty ? "Can't open \(path)." : result.lastErrorLine, kind: .other)
        }
        let folder = String(decoding: data[data.startIndex..<newline], as: UTF8.self)
        var items: [FileItem] = []
        for record in data[data.index(after: newline)...].split(separator: 0) {
            let fields = record.split(separator: 0x09, maxSplits: 4, omittingEmptySubsequences: false)
                .map { String(decoding: $0, as: UTF8.self) }
            guard fields.count == 5 else { continue }
            let name = fields[4]
            if !showHidden && name.hasPrefix(".") { continue }
            items.append(FileItem(
                name: name,
                path: folder == "/" ? "/" + name : folder + "/" + name,
                isDirectory: fields[1] == "d",
                isSymlink: fields[0] == "l",
                size: Int64(fields[2]) ?? 0,
                modified: Double(fields[3]).map { Date(timeIntervalSince1970: $0) }))
        }
        return (folder, items)
    }

    func makeDirectory(_ path: String) async throws {
        try await run("mkdir -- \(Shell.quote(path))")
    }

    func remove(_ paths: [String]) async throws {
        try await run("rm -rf -- " + paths.map(Shell.quote).joined(separator: " "))
    }

    func rename(_ from: String, to: String) async throws {
        try await run("[ ! -e \(Shell.quote(to)) ] || { echo 'Something with that name already exists.' >&2; exit 1; }; mv -- \(Shell.quote(from)) \(Shell.quote(to))")
    }

    /// Copies files and folders between the Mac and the Pi.
    /// `progress` gets a fraction (nil when unknown) and a short status line.
    func transfer(sources: [String], to destinationFolder: String, upload: Bool,
                  handle: ProcessHandle,
                  progress: @escaping (Double?, String) -> Void) async throws {
        let remote = { (path: String) in "\(self.target.destination):\(path)" }
        let destination = destinationFolder.hasSuffix("/") ? destinationFolder : destinationFolder + "/"
        let result: CommandResult

        if let rsync = Self.localRsync, remoteHasRsync {
            // rsync splits -e itself and understands single quotes (but not backslashes).
            let sshCommand = (["/usr/bin/ssh"] + sshArguments)
                .map { $0.contains(" ") ? "'\($0)'" : $0 }
                .joined(separator: " ")
            var arguments = ["-a", "-s", "--partial", "--info=progress2", "--no-inc-recursive", "-e", sshCommand]
            arguments += upload ? sources + [remote(destination)] : sources.map(remote) + [destination]
            progress(0, "Starting…")
            result = await Shell.run(rsync, arguments, handle: handle) { chunk in
                if let update = Self.parseRsyncProgress(chunk) { progress(update.fraction, update.detail) }
            }
        } else {
            var arguments = ["-r", "-p"] + scpArguments
            arguments += upload ? sources + [remote(destination)] : sources.map(remote) + [destination]
            progress(nil, "Copying…")
            result = await Shell.run("/usr/bin/scp", arguments, handle: handle)
        }

        if handle.isCancelled { throw CancellationError() }
        if result.status != 0 { throw SSHError.classify(result) }
    }

    private static let progressPattern = try! NSRegularExpression(
        pattern: #"([\d,]+)B?\s+(\d+)%\s+(\S+/s)\s+(\d+:\d+:\d+)"#)

    /// Reads rsync's --info=progress2 line: "  1,234,567  45%  10.50MB/s  0:00:12 ...".
    static func parseRsyncProgress(_ chunk: String) -> (fraction: Double, detail: String)? {
        let range = NSRange(chunk.startIndex..., in: chunk)
        guard let match = progressPattern.matches(in: chunk, range: range).last else { return nil }
        func group(_ i: Int) -> String { (Range(match.range(at: i), in: chunk)).map { String(chunk[$0]) } ?? "" }
        let bytes = Int64(group(1).replacingOccurrences(of: ",", with: "")) ?? 0
        let percent = Double(group(2)) ?? 0
        let copied = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        return (percent / 100, "\(copied) copied · \(group(3)) · \(group(4)) left")
    }
}
