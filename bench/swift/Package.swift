// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Bench",
    platforms: [.macOS(.v13)],
    dependencies: [.package(url: "https://github.com/apple/pkl-swift", exact: "0.9.0")],
    targets: [
        .executableTarget(name: "Bench", dependencies: [.product(name: "PklSwift", package: "pkl-swift")])
    ],
    swiftLanguageModes: [.v5]
)
