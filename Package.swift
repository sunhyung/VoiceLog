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
        // Runs both transcription engines over the same file so their output can be compared.
        .executable(name: "voicelog-eval", targets: ["VoiceLogEval"]),
    ],
    dependencies: [
        // Diarization, and the Parakeet engine alongside it.
        //
        // - Warning: `from:` accepts anything below 1.0.0, so a routine `swift package update`
        //   can pull the next release — and the next release changes what
        //   `clustering.threshold` *means*, silently, with no compile error to catch it. Read
        //   the upgrade checklist on ``DiarizationEngine`` before moving past 0.15.5, or pin
        //   this to `.exact("0.15.5")` until someone has time to.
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
        .executableTarget(
            name: "VoiceLogEval",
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
