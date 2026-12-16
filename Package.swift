// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "PointChat",
    platforms: [.macOS("15.2")],
    targets: [
        // Everything that talks to Orca or shapes text: no windows, so it can be tested.
        .target(name: "PointChatCore"),
        // The menu bar app.
        .executableTarget(name: "PointChat", dependencies: ["PointChatCore"]),
        .testTarget(name: "PointChatCoreTests", dependencies: ["PointChatCore"]),
    ]
)
