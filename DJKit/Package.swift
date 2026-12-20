// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "DJKit",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [.library(name: "DJKit", targets: ["DJKit"])],
    targets: [
        .target(name: "DJKit"),
        .testTarget(name: "DJKitTests", dependencies: ["DJKit"])
    ]
)
