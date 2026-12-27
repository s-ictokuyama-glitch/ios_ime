// swift-tools-version: 6.1
import Foundation
import PackageDescription

let vendor = "Vendor/azk/Sources/"
let native = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Native")
let settings: [SwiftSetting] = [
    .enableUpcomingFeature("ExistentialAny"),
    .enableUpcomingFeature("MemberImportVisibility"),
    .enableUpcomingFeature("InternalImportsByDefault"),
    .define("ZenzaiCPU")
]
let algorithms = Target.Dependency.product(name: "Algorithms", package: "swift-algorithms")

let package = Package(
    name: "Engine",
    platforms: [.iOS(.v17), .macOS(.v13)],
    products: [
        .library(name: "KanaKanjiConverterModule", targets: ["KanaKanjiConverterModule"])
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-algorithms", exact: "1.2.1"),
        .package(url: "https://github.com/apple/swift-collections", exact: "1.2.1"),
        .package(url: "https://github.com/johnmai-dev/Jinja", exact: "1.1.2")
    ],
    targets: [
        .target(name: "SwiftUtils", dependencies: [algorithms], path: vendor + "SwiftUtils", swiftSettings: settings),
        .target(name: "Hub", path: "Vendor/tokenizers/Sources/Hub",
                resources: [.process("FallbackConfigs")], swiftSettings: [.swiftLanguageMode(.v5)]),
        .target(name: "Tokenizers", dependencies: ["Hub", .product(name: "Jinja", package: "Jinja")],
                path: "Vendor/tokenizers/Sources/Tokenizers", swiftSettings: [.swiftLanguageMode(.v5)]),
        .target(name: "EfficientNGram", dependencies: ["Tokenizers", "Hub"], path: vendor + "EfficientNGram",
                resources: [.copy("tokenizer")], swiftSettings: settings),
        .target(
            name: "CZenzBackend",
            path: vendor + "CZenzBackend",
            cSettings: [
                .define("AZK_ZENZ_BACKEND_ENABLED"), .define("AZK_ZENZ_BUNDLED_LLAMA"),
                .headerSearchPath("../../../llama/include"),
                .headerSearchPath("../../../llama/ggml/include")
            ],
            linkerSettings: [
                .unsafeFlags(["-L" + native.path], .when(platforms: [.linux])),
                .linkedLibrary("ZenzCPU"),
                .linkedLibrary("stdc++", .when(platforms: [.linux])),
                .linkedLibrary("c++", .when(platforms: [.iOS, .macOS])),
                .linkedFramework("Accelerate", .when(platforms: [.iOS, .macOS]))
            ]
        ),
        .target(
            name: "KanaKanjiConverterModule",
            dependencies: [
                "SwiftUtils", "EfficientNGram", "CZenzBackend", algorithms,
                .product(name: "OrderedCollections", package: "swift-collections"),
                .product(name: "HeapModule", package: "swift-collections")
            ],
            path: "Converter", swiftSettings: settings
        )
    ]
)
