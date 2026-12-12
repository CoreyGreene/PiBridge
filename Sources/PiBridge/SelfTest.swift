import Foundation

/// Exercises the SSH side against a real Pi: connect, list, upload, download, rename, delete.
/// Works in a scratch folder (~/pibridge-selftest on the Pi), which it removes at the end.
enum SelfTest {
    static func run(host: String, user: String) {
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            let ok = await check(host: host, user: user)
            print(ok ? "SELFTEST PASSED" : "SELFTEST FAILED")
            done.signal()
        }
        done.wait()
    }

    private static func check(host: String, user: String) async -> Bool {
        let client = SSHClient(target: SSHTarget(host: host, user: user, port: 22, keyPath: ""))
        let fm = FileManager.default
        let scratch = fm.temporaryDirectory.appendingPathComponent("pibridge-selftest-\(UUID().uuidString.prefix(6))")
        do {
            print("transfer tool:", SSHClient.localRsync ?? "scp")
            let info = try await client.connect()
            print("connected:", info.hostname, "home:", info.home, "remote rsync:", client.remoteHasRsync)

            let (home, items) = try await client.list(info.home, showHidden: false)
            print("listed \(home): \(items.count) items, e.g.", items.prefix(4).map(\.name))

            // A tricky name: spaces, an apostrophe and an accent.
            let name = "pibridge test ü's file.txt"
            let folderName = "pibridge test folder"
            try fm.createDirectory(at: scratch.appendingPathComponent(folderName), withIntermediateDirectories: true)
            let file = scratch.appendingPathComponent(name)
            try "hello from the Mac".write(to: file, atomically: true, encoding: .utf8)
            try Data(count: 3_000_000).write(to: scratch.appendingPathComponent(folderName).appendingPathComponent("big.bin"))

            let remoteDir = info.home + "/pibridge-selftest"
            try await client.makeDirectory(remoteDir)
            var lastProgress = ""
            try await client.transfer(sources: [file.path, scratch.appendingPathComponent(folderName).path],
                                      to: remoteDir, upload: true, handle: ProcessHandle()) { f, d in
                lastProgress = "\(Int((f ?? 0) * 100))% \(d)"
            }
            print("upload progress (last):", lastProgress)
            let (_, uploaded) = try await client.list(remoteDir, showHidden: true)
            print("on the Pi:", uploaded.map { "\($0.name)\($0.isDirectory ? "/" : "")" }.sorted())
            guard Set(uploaded.map(\.name)) == [name, folderName] else { print("upload mismatch"); return false }

            try await client.rename(remoteDir + "/" + name, to: remoteDir + "/renamed's.txt")
            let back = scratch.appendingPathComponent("back")
            try fm.createDirectory(at: back, withIntermediateDirectories: true)
            try await client.transfer(sources: [remoteDir + "/renamed's.txt", remoteDir + "/" + folderName],
                                      to: back.path, upload: false, handle: ProcessHandle()) { _, _ in }
            let text = try String(contentsOf: back.appendingPathComponent("renamed's.txt"), encoding: .utf8)
            let bigSize = (try fm.attributesOfItem(atPath: back.appendingPathComponent(folderName + "/big.bin").path)[.size] as? Int) ?? 0
            print("downloaded text:", text, "| folder file size:", bigSize)
            guard text == "hello from the Mac", bigSize == 3_000_000 else { return false }

            do {
                try await client.rename(remoteDir + "/renamed's.txt", to: remoteDir + "/" + folderName)
                print("rename onto existing name was NOT refused"); return false
            } catch { print("rename onto existing name refused:", error.localizedDescription) }

            try await client.remove([remoteDir])
            let (_, after) = try await client.list(info.home, showHidden: false)
            guard !after.contains(where: { $0.name == "pibridge-selftest" }) else { return false }
            print("cleaned up the Pi")

            do {
                _ = try await client.list("/definitely/not/here", showHidden: false)
                return false
            } catch { print("missing folder error:", error.localizedDescription) }

            await client.disconnect()
            try? fm.removeItem(at: scratch)
            return true
        } catch {
            print("error:", error.localizedDescription)
            try? fm.removeItem(at: scratch)
            return false
        }
    }
}
