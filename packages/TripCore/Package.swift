// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "TripCore",
    platforms: [
        .iOS(.v18),
        .macOS(.v15),
    ],
    products: [
        .library(name: "TripCore", targets: ["TripCore"]),
    ],
    targets: [
        .target(
            name: "TripCore",
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .testTarget(
            name: "TripCoreTests",
            dependencies: ["TripCore"]
        ),
    ]
)
