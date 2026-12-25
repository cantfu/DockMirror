// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DockMirror",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "DockMirror", targets: ["DockMirror"])
    ],
    targets: [
        .executableTarget(
            name: "DockMirror",
            path: "Sources/DockMirror"
        )
    ]
)
