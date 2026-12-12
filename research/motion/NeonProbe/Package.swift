// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "NeonProbe", platforms: [.macOS(.v15)],
    dependencies: [
        .package(url: "https://github.com/ChimeHQ/Neon", revision: "38cf4a6a05a6aa1e038b65a16f773c77d4145efc"),
        .package(url: "https://github.com/tree-sitter/tree-sitter-bash", revision: "a06c2e4415e9bc0346c6b86d401879ffb44058f7")
    ],
    targets: [
        .executableTarget(name: "NeonProbe", dependencies: [
            "Neon", .product(name: "TreeSitterBash", package: "tree-sitter-bash")
        ], path: "Sources")
    ])
