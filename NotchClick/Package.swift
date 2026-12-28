// swift-tools-version: 6.1
// The optional "Faster clicks" helper (see Notch/App/FastClicks.swift). Not needed to build or run Notch: without it the
// feature is simply not offered. Build it with NotchClick/build.sh (needs Xcode's Metal toolchain).
import PackageDescription

let package = Package(
    name: "NotchClick", platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/ml-explore/mlx-swift-lm", exact: "3.33.0"),
        .package(url: "https://github.com/huggingface/swift-transformers", exact: "1.4.0"),
    ],
    targets: [.executableTarget(name: "NotchClick", dependencies: [
        .product(name: "MLXVLM", package: "mlx-swift-lm"), .product(name: "MLXLMCommon", package: "mlx-swift-lm"),
        .product(name: "Tokenizers", package: "swift-transformers"),
    ])])
