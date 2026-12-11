// swift-tools-version: 6.2
import PackageDescription

let strict: [SwiftSetting] = [.treatAllWarnings(as: .error)]

let package = Package(
    name: "TranscribeKit",
    defaultLocalization: "en",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "TranscribeKit", targets: ["TranscribeKit"]),
        .executable(name: "transcribe", targets: ["transcribe"]),
        .executable(name: "cohere2-bench", targets: ["cohere2-bench"]),
    ],
    dependencies: [
        .package(
            url: "https://github.com/janishahn/FluidAudio", revision: "d62af4da84d52b97db74d6050da47e1b401896ec",
            traits: []
        ),
        .package(url: "https://github.com/ml-explore/mlx-swift", exact: "0.31.6"),
        .package(url: "https://github.com/ml-explore/mlx-swift-lm", exact: "3.31.4"),
    ],
    targets: [
        .target(
            name: "TranscribeKit",
            dependencies: [
                .product(name: "FluidAudio", package: "FluidAudio"), "CohereTranscribe2",
                .product(name: "MLX", package: "mlx-swift"), .product(name: "MLXLLM", package: "mlx-swift-lm"),
                .product(name: "MLXLMCommon", package: "mlx-swift-lm"),
            ],
            resources: [.process("Localizable.xcstrings"), .copy("Cleanup.safetensors"), .copy("German.words.xz")],
            cSettings: [.define("ACCELERATE_NEW_LAPACK")], swiftSettings: strict),
        .executableTarget(name: "transcribe", dependencies: ["TranscribeKit"], swiftSettings: strict),
        .target(
            name: "CohereTranscribe2",
            dependencies: [.product(name: "MLX", package: "mlx-swift"), .product(name: "MLXNN", package: "mlx-swift")],
            swiftSettings: strict),
        .executableTarget(
            name: "cohere2-bench", dependencies: ["CohereTranscribe2", .product(name: "MLX", package: "mlx-swift")],
            swiftSettings: strict),
        .testTarget(
            name: "TranscribeKitTests", dependencies: ["TranscribeKit", .product(name: "FluidAudio", package: "FluidAudio")],
            resources: [.copy("Fixtures")], swiftSettings: strict),
    ]
)
