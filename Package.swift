// swift-tools-version:5.9
import PackageDescription

// DiamondRushCore: rules of the ViMAP tap-to-match puzzle.
// J2MEKit: a small CLDC/MIDP runtime that runs the original Gameloft Diamond Rush bytecode.
let package = Package(
    name: "DiamondRushCore",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [
        .library(name: "DiamondRushCore", targets: ["DiamondRushCore"]),
        .library(name: "J2MEKit", targets: ["J2MEKit"])
    ],
    targets: [
        .target(name: "DiamondRushCore", path: "Sources/DiamondRushCore"),
        .testTarget(
            name: "DiamondRushCoreTests",
            dependencies: ["DiamondRushCore"],
            path: "Tests/DiamondRushCoreTests"
        ),
        .target(name: "J2MEKit", path: "Sources/J2MEKit"),
        .testTarget(
            name: "J2MEKitTests",
            dependencies: ["J2MEKit"],
            path: "Tests/J2MEKitTests"
        ),
        .executableTarget(name: "j2me-run", dependencies: ["J2MEKit"], path: "Sources/j2me-run")
    ]
)
