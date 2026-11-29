// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "aibar",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "aibar",
            path: "Sources/aibar",
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [.linkedFramework("Carbon")]
        )
    ]
)
