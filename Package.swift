// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "KrnrExtensions",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "KrnrExtensions",
            path: "Sources/KrnrExtensions",
            swiftSettings: [.unsafeFlags(["-swift-version", "5"])]
        ),
    ]
)
