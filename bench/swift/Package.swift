// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "bench",
    platforms: [.macOS(.v26)],
    dependencies: [
        .package(
            url: "https://github.com/janishahn/FluidAudio", revision: "d62af4da84d52b97db74d6050da47e1b401896ec",
            traits: []
        )
    ],
    targets: [
        .executableTarget(
            name: "bench-swift",
            dependencies: [.product(name: "FluidAudio", package: "FluidAudio")],
            path: "Sources"
        ),
    ]
)
