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
                "llama",
            ],
            path: "Sources/ChromeTranscriber",
            linkerSettings: [
                // Where to find llama.framework: next to the binary (swift run) and inside the .app
                .unsafeFlags([
                    "-Xlinker", "-rpath", "-Xlinker", "@loader_path",
                    "-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks",
                ]),
            ]
        ),
        // llama.cpp (runs PLaMo 3 Translate on the GPU)
        .binaryTarget(
            name: "llama",
            url: "https://github.com/ggml-org/llama.cpp/releases/download/b13741/llama-b13741-xcframework.zip",
            checksum: "2d095057eeebddc6b5f60dd21f9967a9e424ff4e8bb4b5840d7f02ebfc6ddc31"
        ),
    ]
)
