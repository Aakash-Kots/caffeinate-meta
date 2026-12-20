// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "caffeinate-meta",
    platforms: [.macOS(.v14)],
    products: [
        // Binary names come from the product names, not the target names.
        .executable(name: "caffeinate-meta", targets: ["CaffeinateCLI"]),
        .executable(name: "caffeinate-metad", targets: ["CaffeinateDaemon"]),
        // The menu-bar app's executable. scripts/build-app.sh wraps it in Caffeinate Meta.app.
        .executable(name: "caffeinate-meta-menubar", targets: ["CaffeinateMenuBar"]),
        // The privileged LaunchDaemon for lid-closed mode. Only runs as root, from a
        // Developer ID-signed release build; see App/README.md.
        .executable(name: "caffeinate-meta-helper", targets: ["CaffeinateHelper"]),
        .library(name: "CaffeinateCore", targets: ["CaffeinateCore"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser", from: "1.5.0"),
    ],
    targets: [
        .target(
            name: "CaffeinateCore",
            linkerSettings: [.linkedFramework("IOKit"), .linkedFramework("Security")]
        ),
        .executableTarget(
            name: "CaffeinateDaemon",
            dependencies: ["CaffeinateCore"]
        ),
        .executableTarget(
            name: "CaffeinateCLI",
            dependencies: [
                "CaffeinateCore",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ]
        ),
        .executableTarget(
            name: "CaffeinateMenuBar",
            dependencies: ["CaffeinateCore"],
            linkerSettings: [.linkedFramework("AppKit"), .linkedFramework("ServiceManagement")]
        ),
        .executableTarget(
            name: "CaffeinateHelper",
            dependencies: ["CaffeinateCore"]
        ),
        .testTarget(
            name: "CaffeinateCoreTests",
            dependencies: ["CaffeinateCore"]
        ),
    ]
)
