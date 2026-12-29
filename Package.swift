// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "quickhand",
    platforms: [.macOS(.v15)],
    targets: [
        .target(name: "Engine", swiftSettings: [.swiftLanguageMode(.v5)]),
        .executableTarget(name: "quickhand", dependencies: ["Engine"], swiftSettings: [.swiftLanguageMode(.v5)]),
        .executableTarget(name: "oneshot", dependencies: ["Engine"], path: "bench/oneshot", swiftSettings: [.swiftLanguageMode(.v5)]),
        .executableTarget(name: "floor", dependencies: ["Engine"], path: "bench/floor", swiftSettings: [.swiftLanguageMode(.v5)]),
        .executableTarget(name: "notify", dependencies: ["Engine"], path: "bench/notify", swiftSettings: [.swiftLanguageMode(.v5)]),
        .executableTarget(name: "front", path: "bench/front", swiftSettings: [.swiftLanguageMode(.v5)]),
        .executableTarget(name: "presence", dependencies: ["Engine"], path: "bench/presence", swiftSettings: [.swiftLanguageMode(.v5)]),
        // Run with ./test.sh: a plain `swift test` cannot find Swift Testing with only the command line tools.
        .testTarget(name: "EngineTests", dependencies: ["Engine"], swiftSettings: [.swiftLanguageMode(.v5)]),
        .executableTarget(name: "fixture", path: "bench/fixtures", exclude: ["build.sh", "browser.sh", "web"], swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
