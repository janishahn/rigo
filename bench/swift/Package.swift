// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "bench",
    platforms: [.macOS(.v26)],
    dependencies: [
        // FluidAudio with vendor/fluidaudio.patch applied; vendor/fluidaudio.sh sets it up.
        .package(path: "../../vendor/FluidAudio")
    ],
    targets: [
        .executableTarget(
            name: "bench-swift",
            dependencies: [.product(name: "FluidAudio", package: "FluidAudio")],
            path: "Sources"
        ),
    ]
)
