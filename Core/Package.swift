// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "M8WriteCore",
    platforms: [.macOS("26.0")],
    products: [.library(name: "M8WriteCore", targets: ["M8WriteCore"])],
    targets: [
        .target(name: "M8WriteCore"),
        .testTarget(name: "M8WriteCoreTests", dependencies: ["M8WriteCore"]),
    ]
)
