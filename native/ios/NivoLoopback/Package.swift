// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "NivoLoopback",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "NivoLoopback", targets: ["NivoLoopback"])],
    targets: [
        .target(name: "NivoLoopback"),
        .testTarget(name: "NivoLoopbackTests", dependencies: ["NivoLoopback"]),
    ]
)
