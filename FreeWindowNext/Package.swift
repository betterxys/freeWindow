// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "FreeWindowNext",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .library(name: "FreeWindowNextCore", targets: ["FreeWindowNextCore"]),
        .executable(name: "FreeWindowNext", targets: ["FreeWindowNext"]),
        .executable(name: "FreeWindowNextTests", targets: ["FreeWindowNextTests"]),
    ],
    targets: [
        .target(
            name: "FreeWindowNextCore",
            path: "Sources/FreeWindowNextCore",
            resources: [
                .copy("Resources/SnoopySprites")
            ]
        ),
        .executableTarget(
            name: "FreeWindowNext",
            dependencies: ["FreeWindowNextCore"],
            path: "Sources/FreeWindowNext"
        ),
        .executableTarget(
            name: "FreeWindowNextTests",
            dependencies: ["FreeWindowNextCore"],
            path: "Sources/FreeWindowNextTests"
        ),
    ]
)
