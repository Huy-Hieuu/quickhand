// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "quickhand",
    platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(name: "fixture", path: "bench/fixtures", exclude: ["build.sh"], swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
