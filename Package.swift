// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "VoiceLog",
    platforms: [
        .macOS("26.0")
    ],
    products: [
        .library(name: "VoiceLogCore", targets: ["VoiceLogCore"]),
        .executable(name: "VoiceLog", targets: ["VoiceLogApp"]),
    ],
    dependencies: [
        .package(url: "https://github.com/FluidInference/FluidAudio.git", from: "0.15.5"),
        // WhisperKit — Whisper large-v3 on Core ML, offered alongside Apple's recognizer
        // because Whisper tends to handle Korean/English code-switching better.
        .package(url: "https://github.com/argmaxinc/argmax-oss-swift.git", from: "1.0.0"),
    ],
    targets: [
        .target(
            name: "VoiceLogCore",
            dependencies: [
                .product(name: "FluidAudio", package: "FluidAudio"),
                .product(name: "WhisperKit", package: "argmax-oss-swift"),
            ]
        ),
        .executableTarget(
            name: "VoiceLogApp",
            dependencies: ["VoiceLogCore"]
        ),
        .testTarget(
            name: "VoiceLogCoreTests",
            dependencies: ["VoiceLogCore"]
        ),
    ]
)
