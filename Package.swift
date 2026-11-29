// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "mutate-ios",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "mutate-ios", targets: ["mutate-ios"]),
        .library(name: "MutateIOSCore", targets: ["MutateIOSCore"]),
    ],
    dependencies: [
        .package(url: "https://github.com/swiftlang/swift-syntax.git", "600.0.0"..<"605.0.0"),
    ],
    targets: [
        .target(
            name: "MutateIOSCore",
            dependencies: [
                .product(name: "SwiftSyntax", package: "swift-syntax"),
                .product(name: "SwiftParser", package: "swift-syntax"),
                .product(name: "SwiftOperators", package: "swift-syntax"),
            ]
        ),
        .executableTarget(name: "mutate-ios", dependencies: ["MutateIOSCore"]),
        .testTarget(name: "MutateIOSCoreTests", dependencies: ["MutateIOSCore"]),
    ]
)
