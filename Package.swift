// swift-tools-version:6.2
// Built by build.command with the Command Line Tools only (no Xcode): see Tools/metal-stub.
import PackageDescription

let package = Package(
    name: "VoicePad",
    platforms: [.macOS("26.0")],
    dependencies: [
        .package(url: "https://github.com/ml-explore/mlx-swift-lm", exact: "3.33.0"),
        .package(url: "https://github.com/huggingface/swift-transformers", .upToNextMinor(from: "1.4.0")),
        .package(path: "vendor/phonon-coreml"),
        // Speaker diarization for meetings; only the Diarizer trait (no TTS, no text-normalization engine).
        .package(url: "https://github.com/FluidInference/FluidAudio", exact: "0.18.7", traits: ["Diarizer"]),
    ],
    targets: [
        .executableTarget(
            name: "VoicePad",
            dependencies: [
                .product(name: "MLXLLM", package: "mlx-swift-lm"),
                .product(name: "MLXLMCommon", package: "mlx-swift-lm"),
                .product(name: "MLXHuggingFace", package: "mlx-swift-lm"),
                .product(name: "Tokenizers", package: "swift-transformers"),
                .product(name: "PhononCoreML", package: "phonon-coreml"),
                .product(name: "FluidAudio", package: "FluidAudio"),
            ],
            swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
