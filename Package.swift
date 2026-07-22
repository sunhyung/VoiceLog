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
        .package(url: "https://github.com/FluidInference/FluidAudio.git", from: "0.15.5")
    ],
    targets: [
        .target(
            name: "VoiceLogCore",
            dependencies: [
                .product(name: "FluidAudio", package: "FluidAudio")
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
