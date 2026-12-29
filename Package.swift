// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "NotchIsland",
    platforms: [
        .macOS("26.0")
    ],
    products: [
        .library(name: "NotchIslandDomain", targets: ["NotchIslandDomain"]),
        .executable(name: "NotchIsland", targets: ["NotchIslandApp"]),
        .executable(name: "notch-ctl", targets: ["NotchCtlCLI"]),
        .executable(name: "NotchIslandSpecs", targets: ["NotchIslandSpecs"])
    ],
    targets: [
        .target(
            name: "NotchIslandDomain",
            path: "Sources/NotchIslandDomain"
        ),
        .executableTarget(
            name: "NotchIslandApp",
            dependencies: ["NotchIslandDomain"],
            path: "Sources/NotchIslandApp",
            swiftSettings: [
                .defaultIsolation(MainActor.self)
            ]
        ),
        .executableTarget(
            name: "NotchCtlCLI",
            dependencies: ["NotchIslandDomain"],
            path: "Sources/NotchCtlCLI"
        ),
        .executableTarget(
            name: "NotchIslandSpecs",
            dependencies: ["NotchIslandDomain"],
            path: "Tests/NotchIslandSpecs"
        )
    ]
)
