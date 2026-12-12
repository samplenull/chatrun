// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "ChatRun",
    platforms: [.macOS("15.0")],
    products: [.executable(name: "ChatRun", targets: ["ChatRun"])],
    targets: [
        .target(name: "RunPOSIX", publicHeadersPath: "include"),
        .target(name: "ChatRunCore", dependencies: ["RunPOSIX"]),
        .executableTarget(name: "ChatRun", dependencies: ["ChatRunCore"]),
        .testTarget(name: "ChatRunCoreTests", dependencies: ["ChatRunCore"])
    ]
)
