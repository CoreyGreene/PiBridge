// swift-tools-version:5.10
// PiBridge: drag-and-drop file transfer between this Mac and a Raspberry Pi over SSH.
// Build the app with ./build.sh (or ./build.sh install to copy it to /Applications).
import PackageDescription

let package = Package(
    name: "PiBridge",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "PiBridge", path: "Sources/PiBridge")
    ]
)
