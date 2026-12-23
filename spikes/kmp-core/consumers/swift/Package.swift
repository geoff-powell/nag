// swift-tools-version: 6.0
import PackageDescription

// Calls the KMP prototype's XCFramework. run.sh copies it here first: SwiftPM only accepts a local binary
// target inside the package. NagKit is a dependency only to compare call costs with NagCore.
let package = Package(
    name: "NagRulesConsumer",
    platforms: [.macOS(.v15)],
    dependencies: [.package(path: "../../../../Packages/NagKit")],
    targets: [
        .binaryTarget(name: "NagRules", path: "NagRules.xcframework"),
        .executableTarget(
            name: "NagRulesConsumer",
            dependencies: ["NagRules", .product(name: "NagCore", package: "NagKit")],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
