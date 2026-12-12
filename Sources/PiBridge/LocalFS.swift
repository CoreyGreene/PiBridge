import AppKit
import Foundation
import UniformTypeIdentifiers

enum LocalFS {
    /// Lists a folder on this Mac.
    static func list(_ path: String, showHidden: Bool) throws -> [FileItem] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey,
                                      .fileSizeKey, .contentModificationDateKey]
        let urls = try FileManager.default.contentsOfDirectory(
            at: URL(fileURLWithPath: path), includingPropertiesForKeys: keys,
            options: showHidden ? [] : [.skipsHiddenFiles])
        return urls.map { url in
            let values = try? url.resourceValues(forKeys: Set(keys))
            let isLink = values?.isSymbolicLink ?? false
            var isDirectory = values?.isDirectory ?? false
            if isLink {
                isDirectory = (try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
            }
            if values?.isPackage == true { isDirectory = false }   // apps and bundles act like files
            return FileItem(name: url.lastPathComponent, path: url.path, isDirectory: isDirectory,
                            isSymlink: isLink, size: Int64(values?.fileSize ?? 0),
                            modified: values?.contentModificationDate)
        }
    }
}

/// Finder-style icons for both panes. Pi files get the icon for their file type.
enum FileIcons {
    private static var cache: [String: NSImage] = [:]

    static func icon(for item: FileItem, side: Side) -> NSImage {
        if side == .local { return NSWorkspace.shared.icon(forFile: item.path) }
        let ext = (item.name as NSString).pathExtension.lowercased()
        let key = item.isDirectory ? "/folder" : ext
        if let cached = cache[key] { return cached }
        let type: UTType = item.isDirectory ? .folder : (UTType(filenameExtension: ext) ?? .data)
        let image = NSWorkspace.shared.icon(for: type)
        cache[key] = image
        return image
    }
}
