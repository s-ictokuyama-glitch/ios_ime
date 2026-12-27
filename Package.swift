// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "PersonalIME",
    platforms: [.iOS(.v17)],
    products: [
        .library(name: "AzooKeyCore", targets: ["AzooKeyCore"])
    ],
    targets: [
        .target(name: "AzooKeyCore", path: "AzooKeyCore"),
        .testTarget(name: "AzooKeyCoreTests", dependencies: ["AzooKeyCore"], path: "Tests")
    ]
)
