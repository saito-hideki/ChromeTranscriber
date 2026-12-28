// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "ChromeTranscriber",
    platforms: [.macOS(.v14)],
    dependencies: [
        // WhisperKit (Apple Silicon 向けに最適化された Whisper)
        .package(url: "https://github.com/argmaxinc/argmax-oss-swift.git", from: "1.0.0"),
        // FluidAudio (Cohere Transcribe を Core ML で動かす)
        .package(url: "https://github.com/FluidInference/FluidAudio.git", from: "0.18.8"),
    ],
    targets: [
        .executableTarget(
            name: "ChromeTranscriber",
            dependencies: [
                .product(name: "WhisperKit", package: "argmax-oss-swift"),
                .product(name: "FluidAudio", package: "FluidAudio"),
            ],
            path: "Sources/ChromeTranscriber"
        ),
    ]
)
