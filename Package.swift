// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "AgentShift",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "AgentShiftApp", targets: ["AgentShiftApp"]),
        .executable(name: "agentshift", targets: ["agentshift"]),
    ],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.11.1"),
    ],
    targets: [
        .target(name: "AgentShiftCore", linkerSettings: [.linkedLibrary("sqlite3")]),
        .executableTarget(name: "AgentShiftApp", dependencies: ["AgentShiftCore", .product(name: "Sparkle", package: "Sparkle")]),
        .executableTarget(name: "agentshift", dependencies: ["AgentShiftCore"]),
        .testTarget(name: "AgentShiftCoreTests", dependencies: ["AgentShiftCore"]),
    ],
    swiftLanguageModes: [.v5]
)
