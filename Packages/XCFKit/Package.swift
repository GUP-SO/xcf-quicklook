// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "XCFKit",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "XCFKit", targets: ["XCFKit"]),
    ],
    targets: [
        .systemLibrary(name: "CZlib"),
        .target(name: "XCFKit", dependencies: ["CZlib"]),
        .testTarget(
            name: "XCFKitTests",
            dependencies: ["XCFKit", "CZlib"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
