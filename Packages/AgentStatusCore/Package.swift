// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "AgentStatusCore",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "AgentStatusCore", targets: ["AgentStatusCore"]),
    ],
    targets: [
        .target(name: "AgentStatusCore"),
        .testTarget(name: "AgentStatusCoreTests", dependencies: ["AgentStatusCore"]),
    ]
)
