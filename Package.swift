// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "AgentReap",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "ProcessNative", path: "Sources/ProcessNative", publicHeadersPath: "include"),
        .executableTarget(
            name: "AgentReap",
            dependencies: ["ProcessNative"],
            path: "Sources/AgentReap",
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [.linkedFramework("Carbon")]
        )
    ]
)
