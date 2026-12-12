import Foundation

/// The result of running a command-line program.
struct CommandResult {
    let status: Int32
    let stdout: Data
    let stderr: String

    var output: String { String(decoding: stdout, as: UTF8.self) }

    /// The last non-empty line of stderr, which is usually the useful part of an error.
    var lastErrorLine: String {
        stderr.split(whereSeparator: \.isNewline).last.map(String.init)?
            .trimmingCharacters(in: .whitespaces) ?? ""
    }
}

/// Lets a running transfer be cancelled from the UI.
final class ProcessHandle: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var cancelled = false

    var isCancelled: Bool { lock.withLock { cancelled } }

    /// Returns false if the handle was cancelled before the process started.
    fileprivate func attach(_ p: Process) -> Bool {
        lock.withLock {
            if cancelled { return false }
            process = p
            return true
        }
    }

    func cancel() {
        let p: Process? = lock.withLock {
            cancelled = true
            return process
        }
        if let p, p.isRunning { p.terminate() }
    }
}

enum Shell {
    /// Runs a program without a shell and collects its output.
    /// `onOutput` receives stdout as it arrives (used for rsync progress).
    static func run(_ executable: String, _ arguments: [String],
                    handle: ProcessHandle? = nil,
                    onOutput: ((String) -> Void)? = nil) async -> CommandResult {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: executable)
                process.arguments = arguments
                process.standardInput = FileHandle.nullDevice
                let out = Pipe(), err = Pipe()
                process.standardOutput = out
                process.standardError = err

                if let handle, !handle.attach(process) {
                    continuation.resume(returning: CommandResult(status: -1, stdout: Data(), stderr: "Cancelled"))
                    return
                }
                do {
                    try process.run()
                } catch {
                    continuation.resume(returning: CommandResult(status: -1, stdout: Data(),
                                                                 stderr: error.localizedDescription))
                    return
                }

                var errData = Data()
                let group = DispatchGroup()
                group.enter()
                DispatchQueue.global().async {
                    errData = drain(err.fileHandleForReading, onChunk: nil)
                    group.leave()
                }
                let outData = drain(out.fileHandleForReading) { chunk in
                    onOutput?(String(decoding: chunk, as: UTF8.self))
                }
                group.wait()
                process.waitUntilExit()
                continuation.resume(returning: CommandResult(
                    status: process.terminationStatus,
                    stdout: outData,
                    stderr: String(decoding: errData, as: UTF8.self)))
            }
        }
    }

    private static func drain(_ handle: FileHandle, onChunk: ((Data) -> Void)?) -> Data {
        var all = Data()
        while true {
            let chunk = handle.availableData
            if chunk.isEmpty { break }
            all.append(chunk)
            onChunk?(chunk)
        }
        return all
    }

    /// Quotes a string for a POSIX shell (used for commands run on the Pi).
    static func quote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
    }
}
