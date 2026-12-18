// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "UmicatAI",
    platforms: [.iOS(.v14), .macOS(.v11)],
    products: [
        .library(name: "UmicatAI", targets: ["UmicatAI"])
    ],
    targets: [
        .target(name: "UmicatAI"),
        .testTarget(name: "UmicatAITests", dependencies: ["UmicatAI"])
    ]
)
