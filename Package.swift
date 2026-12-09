// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "VoiceLog",
    defaultLocalization: "ko",
    platforms: [
        .macOS("26.0")
    ],
    products: [
        .library(name: "VoiceLogCore", targets: ["VoiceLogCore"]),
        .executable(name: "VoiceLog", targets: ["VoiceLogApp"]),
        // Runs both transcription engines over the same file so their output can be compared.
        .executable(name: "voicelog-eval", targets: ["VoiceLogEval"]),
        // Local read-only MCP stdio server exposing saved recordings to Claude / Cursor.
        .executable(name: "voicelog-mcp", targets: ["VoiceLogMCP"]),
    ],
    dependencies: [
        // Diarization, Parakeet v3, and Cohere Transcribe 2 / 2 Nano (Core ML / ANE).
        // FluidAudio 0.18.6+ includes #802 (Euclidean clustering threshold + working auto
        // speaker count and min/max bounds) and native Cohere Transcribe 2.0 / 2.0 Nano support.
        .package(url: "https://github.com/FluidInference/FluidAudio.git", from: "0.18.6"),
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
            ],
            resources: [
                .process("Resources")
            ]
        ),
        .executableTarget(
            name: "VoiceLogApp",
            dependencies: ["VoiceLogCore"]
        ),
        .executableTarget(
            name: "VoiceLogEval",
            dependencies: ["VoiceLogCore"]
        ),
        .executableTarget(
            name: "VoiceLogMCP",
            dependencies: ["VoiceLogCore"]
        ),
        .testTarget(
            name: "VoiceLogCoreTests",
            dependencies: [
                "VoiceLogCore",
                // Named here so the Parakeet language list can be checked against FluidAudio's
                // own `Language` enum. That equality is the point of deriving the list instead
                // of typing it out, and it cannot be asserted without naming the vendor type.
                .product(name: "FluidAudio", package: "FluidAudio"),
            ]
        ),
    ]
)
