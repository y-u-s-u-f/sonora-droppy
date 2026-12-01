// swift-tools-version: 6.2
//
// Tests for Sources/SonoraCore, kept out of the droplet's own package: the
// Store builds no test targets, and `droppykit submit` leaves .droppykit/
// behind. The SonoraCore target here compiles the droplet's own sources.
import PackageDescription

let package = Package(
    name: "SonoraCoreTests",
    platforms: [.macOS(.v14)],
    targets: [
        // Sources/SonoraCore is a symlink to the droplet's own ../../Sources/SonoraCore:
        // SwiftPM refuses a target path outside the package root.
        .target(name: "SonoraCore"),
        .testTarget(name: "SonoraCoreTests", dependencies: ["SonoraCore"])
    ]
)
