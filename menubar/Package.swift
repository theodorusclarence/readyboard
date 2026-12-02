// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ReadyBoard",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "ReadyBoard", path: "Sources/ReadyBoard"),
        .testTarget(name: "ReadyBoardTests", dependencies: ["ReadyBoard"], path: "Tests/ReadyBoardTests"),
    ],
    swiftLanguageModes: [.v5]
)
