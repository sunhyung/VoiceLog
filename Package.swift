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
        // Diarization, and the Parakeet engine alongside it.
        //
        // - Important: Pinned exactly, which is unusual here and deliberate. The next release
        //   will carry FluidInference/FluidAudio#802, and that changes what
        //   `clustering.threshold` *means* — from a cosine similarity to a Euclidean distance,
        //   reversing its direction — with no compile error to catch it. A routine
        //   `swift package update` would have picked it up silently and quietly changed how
        //   every recording is split into speakers.
        //
        //   #802 merged on 2026-08-19 and is not in a release yet, so this pin costs nothing
        //   today. Lift it deliberately, after reading the upgrade checklist on
        //   ``DiarizationEngine`` and re-running the two measurements it names.
        .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.15.5"),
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
