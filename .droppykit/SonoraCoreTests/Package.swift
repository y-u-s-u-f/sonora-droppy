// swift-tools-version: 6.2
//
// Tests for the droplet's sources, kept out of the droplet's own package: the
// Store builds no test targets, and `droppykit submit` leaves .droppykit/
// behind. The SonoraCore and Sonora targets here compile the droplet's own
// sources.
import PackageDescription

let package = Package(
    name: "SonoraCoreTests",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(path: "/Users/yusuf/.local/share/droppykit")
    ],
    targets: [
        // Sources/SonoraCore and Sources/Sonora are symlinks to the droplet's
        // own ../../Sources: SwiftPM refuses a target path outside the package root.
        .target(name: "SonoraCore"),
        .target(
            name: "Sonora",
            dependencies: ["SonoraCore", .product(name: "DroppyKit", package: "droppykit")],
            exclude: ["Localizable.xcstrings"]
        ),
        .testTarget(name: "SonoraCoreTests", dependencies: ["SonoraCore"]),
        .testTarget(
            name: "SonoraTests",
            dependencies: [
                "Sonora",
                "SonoraCore",
                .product(name: "DroppyKit", package: "droppykit"),
                .product(name: "DroppyKitHarness", package: "droppykit")
            ]
        )
    ]
)
