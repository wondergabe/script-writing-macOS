// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "ColdOpen",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "ScriptCore"),
        .executableTarget(name: "ColdOpen", dependencies: ["ScriptCore"]),
        .testTarget(name: "ScriptCoreTests", dependencies: ["ScriptCore"]),
        .testTarget(name: "ColdOpenTests", dependencies: ["ColdOpen", "ScriptCore"]),
    ]
)
