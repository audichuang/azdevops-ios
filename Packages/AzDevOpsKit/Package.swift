// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "AzDevOpsKit",
    platforms: [.iOS(.v26), .macOS(.v26)],
    products: [.library(name: "AzDevOpsKit", targets: ["AzDevOpsKit"])],
    targets: [
        .target(name: "AzDevOpsKit", resources: [.process("Fixtures")]),
        .testTarget(name: "AzDevOpsKitTests", dependencies: ["AzDevOpsKit"], resources: [.process("Fixtures")]),
    ]
)
