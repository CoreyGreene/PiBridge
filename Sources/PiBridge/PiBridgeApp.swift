import SwiftUI

@main
enum Entry {
    static func main() {
        // `PiBridge --selftest host user` checks the SSH side without opening a window.
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--selftest"), args.count > i + 2 {
            SelfTest.run(host: args[i + 1], user: args[i + 2])
            return
        }
        PiBridgeApp.main()
    }
}

struct PiBridgeApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        Window("PiBridge", id: "main") {
            ContentView()
                .environment(model)
                .frame(minWidth: 980, minHeight: 560)
        }
        .defaultSize(width: 1280, height: 800)
        .commands {
            CommandGroup(replacing: .newItem) {}
        }
    }
}
