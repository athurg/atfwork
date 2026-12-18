// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ATFWork",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "ATFWork"),
        .executableTarget(name: "RestartDev"),
        .testTarget(name: "ATFWorkTests", dependencies: ["ATFWork"])
    ]
)
