// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "XCFKit",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "XCFKit", targets: ["XCFKit"]),
    ],
    targets: [
        .target(name: "XCFKit", linkerSettings: [.linkedLibrary("z")]),
        .testTarget(
            name: "XCFKitTests",
            dependencies: ["XCFKit"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
