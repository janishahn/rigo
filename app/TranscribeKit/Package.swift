// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "TranscribeKit",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "TranscribeKit", targets: ["TranscribeKit"]),
        .executable(name: "transcribe", targets: ["transcribe"]),
    ],
    dependencies: [
        // FluidAudio with vendor/fluidaudio.patch applied; vendor/fluidaudio.sh sets it up.
        .package(path: "../../vendor/FluidAudio")
    ],
    targets: [
        .target(
            name: "TranscribeKit", dependencies: [.product(name: "FluidAudio", package: "FluidAudio")],
            // Accelerate's current BLAS interface; the judge's matrix products use it.
            cSettings: [.define("ACCELERATE_NEW_LAPACK")]),
        .executableTarget(name: "transcribe", dependencies: ["TranscribeKit"]),
    ]
)
