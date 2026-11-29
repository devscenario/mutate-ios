// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "ShopKit",
    platforms: [.macOS(.v13), .iOS(.v16)],
    products: [.library(name: "ShopKit", targets: ["ShopKit"])],
    targets: [
        .target(name: "ShopKit"),
        .target(name: "LegacyPricing"),
        .testTarget(name: "ShopKitTests", dependencies: ["ShopKit", "LegacyPricing"]),
    ]
)
