// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "staggerd",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(
            name: "staggerd",
            path: "Sources/staggerd",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("ApplicationServices"),
            ]
        ),
        // Unit and fuzz tests: `swift test` (see "Testing" in the README).
        .testTarget(
            name: "staggerdTests",
            dependencies: ["staggerd"],
            path: "Tests/staggerdTests"
        ),
    ]
)
