// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "Infini",
    platforms: [
        .macOS(.v14)
    ],
    targets: [
        .executableTarget(
            name: "Infini",
            path: "Sources/Infini"
        )
    ]
)
