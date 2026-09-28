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
        .target(name: "Kernels", path: "Kernels"),
        .executableTarget(
            name: "bench-swift",
            dependencies: [.product(name: "FluidAudio", package: "FluidAudio"), "Kernels"],
            path: "Sources"
        ),
    ]
)
