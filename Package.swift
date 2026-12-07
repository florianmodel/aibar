// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "aibar",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.6.0")
    ],
    targets: [
        .executableTarget(
            name: "aibar",
            dependencies: [.product(name: "Sparkle", package: "Sparkle")],
            path: "Sources/aibar",
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .linkedFramework("Carbon"),
                // Sparkle.framework lives in aibar.app/Contents/Frameworks
                .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])
            ]
        ),
        .testTarget(name: "aibarTests", dependencies: ["aibar"], path: "Tests/aibarTests", swiftSettings: [.swiftLanguageMode(.v5)])
    ]
)
