// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "ChromeTranscriber",
    platforms: [.macOS(.v14)],
    dependencies: [
        // WhisperKit (Apple Silicon 向けに最適化された Whisper)
        .package(url: "https://github.com/argmaxinc/argmax-oss-swift.git", from: "1.0.0"),
    ],
    targets: [
        .executableTarget(
            name: "ChromeTranscriber",
            dependencies: [
                .product(name: "WhisperKit", package: "argmax-oss-swift"),
            ],
            path: "Sources/ChromeTranscriber"
        ),
    ]
)
