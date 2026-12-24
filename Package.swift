// swift-tools-version: 6.4
import PackageDescription

/// The app is a library, `FeatherTube`, behind a two-line executable, so tests and benchmarks run the code that ships.
let package = Package(
    name: "FeatherTube",
    // The binary is stamped with this version where its SDK's belongs (swift-driver#2240), and macOS chooses an app's look by that
    // stamp: at macOS 14 the toolbar, search field and sidebar were drawn as macOS 14's. `scripts/yt check shipping` reads it back.
    platforms: [.macOS(.v27)],
    products: [.executable(name: "FeatherTube", targets: ["App"])],
    targets: [
        .target(name: "TubeCore"),
        .target(name: "FeatherTube", dependencies: ["TubeCore"]),
        .executableTarget(name: "App", dependencies: ["FeatherTube"]),
        .testTarget(name: "CoreTests", dependencies: ["TubeCore"]),
        .testTarget(name: "AppTests", dependencies: ["FeatherTube", "TubeCore", "MediaFixtures", "TestSupport"]),
        // In a process of their own: what these use is shared by the whole app (the session, the playback helper, the caches).
        .testTarget(name: "PlaybackTests", dependencies: ["FeatherTube", "TubeCore", "MediaFixtures", "TestSupport"]),
        // What both of those stand on: made-up feeds, accounts and preferences, and a player that asks nobody for anything.
        .target(name: "TestSupport", dependencies: ["FeatherTube", "TubeCore", "MediaFixtures"], path: "Tests/TestSupport"),
        // Video made on the spot and a slow, distant server for it, for the tests of a start and the benchmark.
        .target(name: "MediaFixtures", path: "Tests/MediaFixtures"),
        .executableTarget(name: "bench", dependencies: ["FeatherTube", "TubeCore", "MediaFixtures"], path: "Tests/Bench"),
        .executableTarget(name: "ResolveBench", dependencies: ["TubeCore"], path: "Tests/ResolveBench"),
        .executableTarget(name: "SeekBench", dependencies: ["FeatherTube"], path: "Tests/SeekBench")
    ],
    swiftLanguageModes: [.v6]
)
