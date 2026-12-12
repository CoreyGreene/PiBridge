import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model

        VStack(spacing: 0) {
            ConnectionBar()
            Divider()
            HStack(spacing: 0) {
                FilePane(pane: model.local)
                middleButtons
                FilePane(pane: model.remote)
            }
            .padding(10)
            if !model.transfers.isEmpty {
                Divider()
                TransferList()
            }
        }
        .task { model.loadLocal(model.local.path, recordHistory: false) }
        .alert(model.pendingAction?.title ?? "",
               isPresented: Binding(get: { model.pendingAction != nil },
                                    set: { if !$0 { model.pendingAction = nil } }),
               presenting: model.pendingAction) { action in
            Button(action.confirmTitle, role: action.destructive ? .destructive : nil) { action.action() }
            Button("Cancel", role: .cancel) {}
        } message: { action in
            Text(action.message)
        }
    }

    /// Arrow buttons between the panes, for when dragging isn't handy.
    private var middleButtons: some View {
        VStack(spacing: 14) {
            Spacer()
            Button { model.uploadSelection() } label: {
                Image(systemName: "arrow.right.circle.fill").font(.system(size: 26))
            }
            .help("Copy the selected Mac files to the Pi")
            .disabled(!model.isConnected || model.local.selection.isEmpty)
            Button { model.downloadSelection() } label: {
                Image(systemName: "arrow.left.circle.fill").font(.system(size: 26))
            }
            .help("Copy the selected Pi files to this Mac")
            .disabled(!model.isConnected || model.remote.selection.isEmpty)
            Spacer()
        }
        .buttonStyle(.borderless)
        .frame(width: 52)
    }
}

struct TransferList: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Transfers").font(.headline)
                Spacer()
                Button("Clear Finished") { model.clearFinished() }
                    .disabled(!model.transfers.contains { $0.state != .running })
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            List(model.transfers) { TransferRow(transfer: $0) }
                .listStyle(.plain)
        }
        .frame(height: 170)
    }
}

struct TransferRow: View {
    let transfer: Transfer

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: transfer.direction == .upload ? "arrow.up.circle.fill" : "arrow.down.circle.fill")
                .font(.title2)
                .foregroundStyle(iconColor)
            VStack(alignment: .leading, spacing: 3) {
                Text(transfer.summary).lineLimit(1).truncationMode(.middle)
                switch transfer.state {
                case .running:
                    if let fraction = transfer.fraction {
                        ProgressView(value: fraction)
                    } else {
                        ProgressView().progressViewStyle(.linear)
                    }
                    Text(transfer.detail).font(.caption).foregroundStyle(.secondary)
                case .done:
                    Text("Done").font(.caption).foregroundStyle(.green)
                case .cancelled:
                    Text("Cancelled").font(.caption).foregroundStyle(.secondary)
                case .failed(let message):
                    Text(message).font(.caption).foregroundStyle(.red).lineLimit(2)
                }
            }
            Spacer()
            if transfer.state == .running {
                Button { transfer.handle.cancel() } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .help("Cancel")
            }
        }
        .padding(.vertical, 3)
    }

    private var iconColor: Color {
        switch transfer.state {
        case .running: .accentColor
        case .done: .green
        case .cancelled: .secondary
        case .failed: .red
        }
    }
}
