// swift-tools-version:5.10
// The native macOS shell of Nivo Setup. The work happens in the Rust core, reached through the
// bundled `nivo-setup-bridge` helper (JSON lines over a pipe); this package is only the UI.
import PackageDescription

let package = Package(
    name: "NivoSetup",
    defaultLocalization: "en",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "NivoSetup",
            path: "Sources/NivoSetup",
            resources: [.process("Resources")]
        ),
        .testTarget(
            name: "NivoSetupTests",
            dependencies: ["NivoSetup"],
            path: "Tests/NivoSetupTests"
        ),
    ]
)
