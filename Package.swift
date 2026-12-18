// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ATFWork",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "UpdateCore"),
        .executableTarget(name: "UpdateHelper", dependencies: ["UpdateCore"]),
        .executableTarget(name: "ATFWork", dependencies: ["UpdateCore"]),
        .executableTarget(name: "RestartDev"),
        .testTarget(name: "ATFWorkTests", dependencies: ["ATFWork", "UpdateCore"])
    ]
)
