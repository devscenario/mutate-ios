// swift-tools-version:5.9
import PackageDescription

/// Objective-C and Objective-C++ only, sources and tests: mutate-ios runs its Objective-C worker here.
let package = Package(
    name: "ObjCKit",
    platforms: [.macOS(.v13)],
    products: [.library(name: "Geometry", targets: ["Geometry"])],
    targets: [
        .target(name: "Geometry"),
        .testTarget(name: "GeometryTests", dependencies: ["Geometry"]),
    ]
)
