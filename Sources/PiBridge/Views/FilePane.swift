import SwiftUI
import UniformTypeIdentifiers

/// One file browser: this Mac on the left, the Pi on the right.
struct FilePane: View {
    @Environment(AppModel.self) private var model
    @Bindable var pane: PaneState

    @State private var pathText = ""
    @State private var askingNewFolder = false
    @State private var renaming: FileItem?
    @State private var nameText = ""

    private var isRemote: Bool { pane.side == .remote }
    private var isAvailable: Bool { !isRemote || model.isConnected }

    var body: some View {
        VStack(spacing: 0) {
            titleBar
            Divider()
            navigationBar
            Divider()
            ZStack {
                table.opacity(isAvailable ? 1 : 0)
                if !isAvailable { notConnected }
                if pane.isLoading && pane.items.isEmpty { ProgressView() }
            }
            if let error = pane.error { errorBanner(error) }
            Divider()
            footer
        }
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(pane.isDropTarget ? Color.accentColor : Color(nsColor: .separatorColor),
                              lineWidth: pane.isDropTarget ? 3 : 1)
        }
        .onDrop(of: isRemote ? [.fileURL] : [.piBridgeRemoteItem], isTargeted: $pane.isDropTarget) { providers in
            model.handleDrop(providers, on: pane.side)
        }
        .onAppear { pathText = pane.path }
        .onChange(of: pane.path) { _, new in pathText = new }
        .alert("New Folder", isPresented: $askingNewFolder) {
            TextField("Name", text: $nameText)
            Button("Create") { Task { await model.makeFolder(named: nameText, in: pane) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("in \(pane.path)")
        }
        .alert("Rename", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $nameText)
            Button("Rename") {
                if let item = renaming { Task { await model.rename(item, to: nameText, in: pane) } }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    // MARK: Pieces

    private var titleBar: some View {
        HStack(spacing: 8) {
            Image(systemName: isRemote ? "cpu" : "desktopcomputer")
                .foregroundStyle(isRemote ? Color(red: 0.77, green: 0.10, blue: 0.29) : .accentColor)
            Text(isRemote ? model.remoteTitle : (Host.current().localizedName ?? "This Mac"))
                .font(.headline)
            if isRemote, model.isConnected {
                Text(model.target.label).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if pane.isLoading { ProgressView().controlSize(.small) }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
    }

    private var navigationBar: some View {
        HStack(spacing: 4) {
            Button { Task { await model.goBack(pane) } } label: { Image(systemName: "chevron.left") }
                .disabled(pane.history.isEmpty)
                .help("Back")
            Button { Task { await model.goUp(pane) } } label: { Image(systemName: "arrow.up") }
                .disabled(pane.path == "/")
                .help("Enclosing folder")
            Menu {
                ForEach(model.places(for: pane.side), id: \.1) { name, path in
                    Button(name) { Task { await model.load(pane, path) } }
                }
            } label: { Image(systemName: "house") }
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Go to a common folder")
            TextField("Path", text: $pathText)
                .textFieldStyle(.roundedBorder)
                .font(.system(.body, design: .monospaced))
                .onSubmit {
                    Task {
                        await model.load(pane, pathText)
                        pathText = pane.path   // a bad path leaves the box showing where we still are
                    }
                }
            Button { Task { await model.load(pane, recordHistory: false) } } label: { Image(systemName: "arrow.clockwise") }
                .help("Refresh")
            Toggle(isOn: $pane.showHidden) { Image(systemName: pane.showHidden ? "eye" : "eye.slash") }
                .toggleStyle(.button)
                .help("Show hidden files")
                .onChange(of: pane.showHidden) { Task { await model.load(pane, recordHistory: false) } }
            Button { nameText = "New Folder"; askingNewFolder = true } label: { Image(systemName: "folder.badge.plus") }
                .help("New folder")
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .disabled(!isAvailable)
    }

    private var table: some View {
        Table(of: FileItem.self, selection: $pane.selection, sortOrder: $pane.sortOrder) {
            TableColumn("Name", value: \.name, comparator: .localizedStandard) { item in
                HStack(spacing: 6) {
                    Image(nsImage: FileIcons.icon(for: item, side: pane.side))
                        .resizable()
                        .frame(width: 16, height: 16)
                    Text(item.name).lineLimit(1).truncationMode(.middle)
                    if item.isSymlink {
                        Image(systemName: "arrowshape.turn.up.right.fill")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
            TableColumn("Size", value: \.sortSize) { item in
                Text(item.isDirectory ? "--" : ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .width(min: 60, ideal: 80, max: 110)
            TableColumn("Modified", value: \.sortDate) { item in
                Text(item.modified?.formatted(date: .abbreviated, time: .shortened) ?? "")
                    .foregroundStyle(.secondary)
            }
            .width(min: 90, ideal: 150, max: 200)
        } rows: {
            ForEach(pane.sortedItems) { item in
                TableRow(item).itemProvider { model.dragProvider(for: item, side: pane.side) }
            }
        }
        .contextMenu(forSelectionType: FileItem.ID.self) { ids in
            contextMenu(for: pane.items.filter { ids.contains($0.id) })
        } primaryAction: { ids in
            if ids.count == 1, let item = pane.items.first(where: { ids.contains($0.id) }) {
                Task { await model.open(item, in: pane) }
            }
        }
        .onDeleteCommand { model.askToDelete(pane.selectedItems, in: pane) }
    }

    @ViewBuilder private func contextMenu(for items: [FileItem]) -> some View {
        if items.isEmpty {
            Button("New Folder…") { nameText = "New Folder"; askingNewFolder = true }
            Button("Refresh") { Task { await model.load(pane, recordHistory: false) } }
        } else {
            if items.count == 1, items[0].isDirectory {
                Button("Open") { Task { await model.open(items[0], in: pane) } }
            }
            if isRemote {
                Button("Download to Mac (\(shortPath(model.local.path)))") { model.download(items.map(\.path)) }
            } else {
                Button("Upload to Pi (\(shortPath(model.remote.path)))") { model.upload(items.map(\.path)) }
                    .disabled(!model.isConnected)
                if items.count == 1, !items[0].isDirectory {
                    Button("Open on Mac") { Task { await model.open(items[0], in: pane) } }
                }
                Button("Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting(items.map { URL(fileURLWithPath: $0.path) })
                }
            }
            Divider()
            if items.count == 1 {
                Button("Rename…") { nameText = items[0].name; renaming = items[0] }
            }
            Button("Copy Path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(items.map(\.path).joined(separator: "\n"), forType: .string)
            }
            Divider()
            Button(isRemote ? "Delete…" : "Move to Trash", role: .destructive) {
                model.askToDelete(items, in: pane)
            }
        }
    }

    private var notConnected: some View {
        ContentUnavailableView {
            Label("Not connected", systemImage: "cable.connector.slash")
        } description: {
            Text("Type your Pi's address above and click Connect.\nThen drag files between the two sides.")
        }
    }

    private func errorBanner(_ text: String) -> some View {
        HStack {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text(text).font(.callout).lineLimit(2)
            Spacer()
            Button { pane.error = nil } label: { Image(systemName: "xmark") }.buttonStyle(.borderless)
        }
        .padding(8)
        .background(.orange.opacity(0.12))
    }

    private var footer: some View {
        HStack {
            Text(countText).font(.caption).foregroundStyle(.secondary)
            Spacer()
            Text(isRemote ? "Drop files here to copy them to the Pi" : "Drop Pi files here to copy them to this Mac")
                .font(.caption).foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
    }

    private var countText: String {
        guard isAvailable else { return "" }
        let n = pane.items.count
        let base = n == 1 ? "1 item" : "\(n) items"
        let selected = pane.selectedItems
        guard !selected.isEmpty else { return base }
        let bytes = selected.filter { !$0.isDirectory }.reduce(Int64(0)) { $0 + $1.size }
        return "\(selected.count) of \(base) selected"
            + (bytes > 0 ? ", \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))" : "")
    }

    /// The folder name for menus: "Videos" for /home/corey/Videos, "/" for the root.
    private func shortPath(_ path: String) -> String {
        path == "/" ? "/" : (path as NSString).lastPathComponent
    }
}
