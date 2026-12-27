// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ResticKit",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "ResticKit", targets: ["ResticKit"]),
    ],
    targets: [
        .target(name: "ResticKit"),
        .testTarget(name: "ResticKitTests", dependencies: ["ResticKit"]),
    ]
)
