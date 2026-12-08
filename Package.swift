// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Sguardo",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Sguardo", targets: ["Sguardo"]),
        .executable(name: "gaze-bench", targets: ["GazeBench"]),
        .executable(name: "gaze-replay", targets: ["GazeReplay"]),
        .executable(name: "gaze-record", targets: ["GazeRecord"]),
        .executable(name: "gaze-coreml-check", targets: ["GazeCoreMLCheck"])
    ],
    targets: [
        .target(name: "GazeCore"),
        .target(name: "CMediaPipe", cSettings: [.headerSearchPath("vendor")]),
        .target(name: "GazeVision", dependencies: ["GazeCore", "CMediaPipe"]),
        .executableTarget(name: "Sguardo", dependencies: ["GazeCore", "GazeVision"]),
        .executableTarget(name: "GazeBench", dependencies: ["GazeCore"]),
        .executableTarget(name: "GazeReplay", dependencies: ["GazeCore", "GazeVision"]),
        .executableTarget(name: "GazeRecord", dependencies: ["GazeCore"]),
        .executableTarget(name: "GazeCoreMLCheck", dependencies: ["GazeVision"]),
        .testTarget(name: "GazeCoreTests", dependencies: ["GazeCore"])
    ],
    swiftLanguageModes: [.v5]
)
