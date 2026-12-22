// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Arya",
    platforms: [
        .macOS(.v13)
    ],
    dependencies: [
        // Vapor web framework
        .package(url: "https://github.com/vapor/vapor.git", from: "4.99.0"),
        // HTML parser for ThePosterDB's pages (it has no API). Pure Swift,
        // builds on Linux.
        .package(url: "https://github.com/scinfu/SwiftSoup.git", .upToNextMinor(from: "2.7.7"))
    ],
    targets: [
        .executableTarget(
            name: "App",
            dependencies: [
                .product(name: "Vapor", package: "vapor"),
                .product(name: "SwiftSoup", package: "SwiftSoup")
            ],
            swiftSettings: swiftSettings
        )
    ]
)

var swiftSettings: [SwiftSetting] {
    [
        // Enables better optimisation and concurrency checking.
        .enableUpcomingFeature("DisableOutwardActorInference"),
        .enableExperimentalFeature("StrictConcurrency=targeted")
    ]
}
