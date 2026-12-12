// swift-tools-version: 6.2
import PackageDescription
let package = Package(name: "GPUProbe", platforms: [.macOS(.v15)],
    dependencies: [
        .package(url: "https://github.com/alex-cova/Penumbra", revision: "edd46a1d60d529b86cc5a8c4c0a9ce45dd295335"),
        .package(url: "https://github.com/migueldeicaza/SwiftTerm", revision: "edc7e020c9f49437c5bf51032a474306f3635bd8")
    ], targets: [
        .executableTarget(name: "Grid", dependencies: ["SwiftTerm"]),
        .executableTarget(name: "Editor", dependencies: ["Penumbra"])
    ])
