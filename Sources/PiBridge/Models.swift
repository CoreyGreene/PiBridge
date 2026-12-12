import AppKit
import Foundation
import Observation
import UniformTypeIdentifiers

extension UTType {
    /// What a row dragged out of the Pi pane carries: the file's path on the Pi.
    static let piBridgeRemoteItem = UTType(exportedAs: "com.coreygreene.pibridge.remote-item")
}

struct FileItem: Identifiable, Hashable {
    let name: String
    let path: String
    let isDirectory: Bool
    let isSymlink: Bool
    let size: Int64
    let modified: Date?

    var id: String { path }
    var sortDate: Date { modified ?? .distantPast }
    var sortSize: Int64 { isDirectory ? -1 : size }
}

enum Side { case local, remote }

/// One of the two file browsers.
@Observable
final class PaneState {
    let side: Side
    var path: String
    var items: [FileItem] = []
    var selection = Set<FileItem.ID>()
    var sortOrder = [KeyPathComparator(\FileItem.name, comparator: .localizedStandard)]
    var showHidden = false
    var isLoading = false
    var error: String?
    var history: [String] = []
    var isDropTarget = false

    init(side: Side, path: String) {
        self.side = side
        self.path = path
    }

    /// Folders first, then files, each in the chosen order.
    var sortedItems: [FileItem] {
        items.filter(\.isDirectory).sorted(using: sortOrder)
            + items.filter { !$0.isDirectory }.sorted(using: sortOrder)
    }

    var selectedItems: [FileItem] { items.filter { selection.contains($0.id) } }

    func child(named name: String) -> String {
        path == "/" ? "/" + name : path + "/" + name
    }

    var parent: String {
        let p = (path as NSString).deletingLastPathComponent
        return p.isEmpty ? "/" : p
    }
}

@Observable
final class Transfer: Identifiable {
    enum Direction { case upload, download }
    enum State: Equatable { case running, done, failed(String), cancelled }

    let id = UUID()
    let direction: Direction
    let names: [String]
    let destination: String
    var fraction: Double?
    var detail = ""
    var state: State = .running
    let handle = ProcessHandle()

    init(direction: Direction, names: [String], destination: String) {
        self.direction = direction
        self.names = names
        self.destination = destination
    }

    var summary: String {
        let what = names.count == 1 ? "“\(names[0])”" : "\(names.count) items"
        return direction == .upload ? "\(what) → Pi: \(destination)" : "\(what) → Mac: \(destination)"
    }
}

/// A question that needs a yes before something happens (replace, delete).
struct PendingAction: Identifiable {
    let id = UUID()
    let title: String
    let message: String
    let confirmTitle: String
    let destructive: Bool
    let action: () -> Void
}

enum ConnectionStatus: Equatable {
    case disconnected
    case connecting
    case connected(hostname: String)
    case failed(String, SSHError.Kind)
}

