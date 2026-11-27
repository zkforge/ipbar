// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "IPBar",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "IPBar", targets: ["IPBar"])],
    targets: [
        .executableTarget(name: "IPBar"),
        .testTarget(name: "IPBarTests", dependencies: ["IPBar"])
    ],
    swiftLanguageModes: [.v5]
)
