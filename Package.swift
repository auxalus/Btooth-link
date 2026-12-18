// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "MacLink",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "MacLink", targets: ["MacLinkApp"]),
        .library(name: "MacLinkKit", targets: ["MacLinkKit"]),
    ],
    targets: [
        .target(
            name: "MacLinkKit",
            linkerSettings: [.linkedFramework("IOBluetooth")]
        ),
        .executableTarget(
            name: "MacLinkApp",
            dependencies: ["MacLinkKit"],
            resources: [.process("Resources")]
        ),
        .testTarget(
            name: "MacLinkKitTests",
            dependencies: ["MacLinkKit"]
        ),
    ]
)
