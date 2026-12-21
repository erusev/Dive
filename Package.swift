// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Dive",
    platforms: [.macOS(.v26)],
    targets: [
        // Menu-bar app. Wrapped into a signed build/Dive.app by scripts/build_app.sh.
        .executableTarget(name: "Dive", path: "Dive"),
        .testTarget(name: "DiveTests", dependencies: ["Dive"], path: "Tests"),
    ]
)
