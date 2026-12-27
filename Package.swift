// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "PersonalIME",
    platforms: [.iOS(.v17)],
    products: [
        .library(name: "AzooKeyCore", targets: ["AzooKeyCore"]),
        .executable(name: "ime-bench", targets: ["IMEBench"])
    ],
    dependencies: [.package(path: "Engine")],
    targets: [
        .target(name: "AzooKeyCore", dependencies: [
            .product(name: "KanaKanjiConverterModule", package: "Engine")
        ], path: "AzooKeyCore"),
        .executableTarget(name: "IMEBench", dependencies: [
            "AzooKeyCore", .product(name: "KanaKanjiConverterModule", package: "Engine")
        ], path: "Bench"),
        .testTarget(name: "AzooKeyCoreTests", dependencies: [
            "AzooKeyCore", .product(name: "KanaKanjiConverterModule", package: "Engine")
        ], path: "Tests")
    ]
)
