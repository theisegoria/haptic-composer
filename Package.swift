// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "HapticComposer",
    platforms: [.macOS("27.0")],
    products: [
        .library(name: "StudioKit", targets: ["StudioKit"]),
        .executable(name: "haptic-composer", targets: ["CommandLineTool"])
    ],
    targets: [
        .target(name: "HapticRuntime", path: "Runtime", publicHeadersPath: "."),
        .target(name: "StudioKit", dependencies: ["HapticRuntime"], path: "Sources/Kit"),
        .executableTarget(name: "CommandLineTool", dependencies: ["StudioKit"], path: "Sources/CLI"),
        .testTarget(name: "KitTests", dependencies: ["StudioKit"], path: "Tests/KitTests", exclude: ["Fixtures"])
    ]
)
