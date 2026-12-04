// swift-tools-version: 5.10
// NivoCore: the MCP server that runs on the phone. No UIKit or SwiftUI, so it builds and tests on Linux;
// what only iOS has (the keychain, ImageIO, the runner launcher) comes in through CoreHost.
import PackageDescription

let package = Package(
    name: "NivoCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "NivoCore", targets: ["NivoCore"])],
    targets: [
        .target(name: "NivoCore"),
        .testTarget(name: "NivoCoreTests", dependencies: ["NivoCore"]),
        // Drives look/do against a real WebDriverAgent in the iOS Simulator (CI's simulator job).
        .executableTarget(name: "nivo-sim-check", dependencies: ["NivoCore"]),
        // NivoCore on a Mac for an iOS Simulator, as a stdio MCP server that nivo-mcp starts (#609).
        .executableTarget(name: "nivo-core-mac", dependencies: ["NivoCore"]),
    ]
)
