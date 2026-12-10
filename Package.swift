// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "RadialConvert",
    // String form works with SwiftPM 6.0 as well as newer manifests.
    platforms: [.macOS("26.0")],
    products: [.executable(name: "RadialConvert", targets: ["RadialConvert"])],
    targets: [
        .executableTarget(name: "RadialConvert", path: "Sources/RadialConvert"),
        .testTarget(name: "RadialConvertTests", dependencies: ["RadialConvert"], path: "Tests/RadialConvertTests")
    ],
    swiftLanguageModes: [.v5]
)
