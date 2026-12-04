// swift-tools-version: 6.2
import PackageDescription

// Our own targets build with warnings as errors (TESTING.md); CohereTranscribe is speech-swift's code.
let strict: [SwiftSetting] = [.treatAllWarnings(as: .error)]

let package = Package(
    name: "TranscribeKit",
    defaultLocalization: "en",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "TranscribeKit", targets: ["TranscribeKit"]),
        .executable(name: "transcribe", targets: ["transcribe"]),
    ],
    dependencies: [
        // FluidAudio 0.17.2 with our changes, the fork's `rigo` branch. Without its default trait, which links a text
        // normalizer only its text-to-speech uses.
        .package(
            url: "https://github.com/janishahn/FluidAudio", revision: "d62af4da84d52b97db74d6050da47e1b401896ec",
            traits: []
        ),
        // Building its Metal shaders needs Xcode's Metal Toolchain: xcodebuild -downloadComponent MetalToolchain.
        .package(url: "https://github.com/ml-explore/mlx-swift", exact: "0.31.6"),
        // Gemma 4 for the smoothing (`Gemma`); this release keeps mlx-swift at 0.31, so Cohere runs on the same MLX.
        .package(url: "https://github.com/ml-explore/mlx-swift-lm", exact: "3.31.4"),
    ],
    targets: [
        // Cohere Transcribe's model code from speech-swift; see its README.
        .target(
            name: "CohereTranscribe",
            dependencies: [
                .product(name: "MLX", package: "mlx-swift"), .product(name: "MLXNN", package: "mlx-swift"),
                .product(name: "MLXFast", package: "mlx-swift"), .product(name: "MLXFFT", package: "mlx-swift"),
            ],
            exclude: ["README.md", "LICENSE", "LICENSE-mlx-audio-swift"]),
        .target(
            name: "TranscribeKit",
            dependencies: [
                .product(name: "FluidAudio", package: "FluidAudio"), "CohereTranscribe",
                .product(name: "MLX", package: "mlx-swift"), .product(name: "MLXLLM", package: "mlx-swift-lm"),
                .product(name: "MLXLMCommon", package: "mlx-swift-lm"),
            ],
            // Speakers' default names, in the app's language, the cleanup's fine-tuning (`Cleanup`) and the smoothing's
            // German words (`Smoother`).
            resources: [.process("Localizable.xcstrings"), .copy("Cleanup.safetensors"), .copy("German.words.xz")],
            // Accelerate's current BLAS interface; the judge's matrix products use it.
            cSettings: [.define("ACCELERATE_NEW_LAPACK")], swiftSettings: strict),
        .executableTarget(name: "transcribe", dependencies: ["TranscribeKit"], swiftSettings: strict),
        // The edit model, the stored formats and the export, on fixtures; no models. See TESTING.md.
        .testTarget(
            name: "TranscribeKitTests", dependencies: ["TranscribeKit", .product(name: "FluidAudio", package: "FluidAudio")],
            resources: [.copy("Fixtures")], swiftSettings: strict),
    ]
)
