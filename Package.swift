// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Dive",
    platforms: [.macOS(.v26)],
    targets: [
        // Core agent loop, model client, Holo4 tools, screen capture, Accessibility, and speech-to-text.
        .target(name: "DiveCore"),
        // Menu-bar app. Wrapped into a signed build/Dive.app by scripts/build_app.sh.
        .executableTarget(name: "Dive", dependencies: ["DiveCore"]),
        .testTarget(name: "DiveCoreTests", dependencies: ["DiveCore"]),
    ]
)
