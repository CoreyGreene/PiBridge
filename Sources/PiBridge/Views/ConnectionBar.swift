import SwiftUI

/// The strip across the top: which Pi, which user, which key, and Connect.
struct ConnectionBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                statusIcon

                field("Pi address") {
                    HStack(spacing: 2) {
                        TextField("Pi address", text: $model.host, prompt: Text("raspberrypi.local"))
                            .frame(width: 170)
                            .onSubmit { Task { await model.connect() } }
                        Menu {
                            if model.recents.isEmpty { Text("No recent Pis yet") }
                            ForEach(model.recents, id: \.self) { t in
                                Button(t.label) { model.use(t) }
                            }
                        } label: { Image(systemName: "clock.arrow.circlepath") }
                            .menuStyle(.borderlessButton)
                            .menuIndicator(.hidden)
                            .fixedSize()
                            .help("Pis you've connected to before")
                    }
                }
                field("User") {
                    TextField("User", text: $model.user, prompt: Text("pi")).frame(width: 90)
                }
                field("Port") {
                    TextField("Port", text: $model.port).frame(width: 46)
                }
                field("SSH key") {
                    HStack(spacing: 4) {
                        Picker("SSH key", selection: $model.keyPath) {
                            Text("Automatic (ssh config / agent)").tag("")
                            ForEach(model.availableKeys, id: \.self) { path in
                                Text((path as NSString).lastPathComponent).tag(path)
                            }
                            if !model.keyPath.isEmpty, !model.availableKeys.contains(model.keyPath) {
                                Text((model.keyPath as NSString).lastPathComponent).tag(model.keyPath)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 190)
                        Button("Choose…") { model.chooseKeyFile() }
                    }
                }

                Spacer(minLength: 8)

                Menu {
                    Button("Install My Key on This Pi…") { model.installKey() }
                    Button("Create a New Key") { Task { await model.createKey() } }
                    Divider()
                    Button("Forget This Pi's Host Key") { Task { await model.forgetHostKey() } }
                    Button("Show .ssh Folder in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([model.sshFolder])
                    }
                } label: {
                    Label("Keys", systemImage: "key")
                }
                .fixedSize()
                .disabled(model.isBusyConnecting)

                connectButton
            }
            .textFieldStyle(.roundedBorder)

            messageRow
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private func field<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            content()
                .disabled(model.isConnected || model.isBusyConnecting)
        }
    }

    private var statusIcon: some View {
        let (color, symbol): (Color, String) = switch model.status {
        case .connected: (.green, "checkmark.circle.fill")
        case .connecting: (.orange, "circle.dotted")
        case .failed: (.red, "exclamationmark.triangle.fill")
        case .disconnected: (.secondary, "circle")
        }
        return Image(systemName: symbol)
            .font(.title2)
            .foregroundStyle(color)
            .frame(width: 26)
            .help(statusText)
    }

    private var statusText: String {
        switch model.status {
        case .connected(let hostname): "Connected to \(hostname)"
        case .connecting: "Connecting…"
        case .failed(let message, _): message
        case .disconnected: "Not connected"
        }
    }

    @ViewBuilder private var connectButton: some View {
        switch model.status {
        case .connected:
            Button("Disconnect") { Task { await model.disconnect() } }
                .controlSize(.large)
        case .connecting:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Connecting…")
            }
            .frame(minWidth: 100)
        default:
            Button("Connect") { Task { await model.connect() } }
                .controlSize(.large)
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
        }
    }

    @ViewBuilder private var messageRow: some View {
        if case .failed(let message, let kind) = model.status {
            HStack(spacing: 8) {
                Text(message).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                switch kind {
                case .needsKey:
                    Button("Install My Key on This Pi…") { model.installKey() }
                case .hostKeyChanged:
                    Button("Forget Old Host Key") { Task { await model.forgetHostKey() } }
                default:
                    EmptyView()
                }
            }
            .font(.callout)
        } else if let notice = model.notice {
            Text(notice).font(.callout).foregroundStyle(.secondary)
        }
    }
}
