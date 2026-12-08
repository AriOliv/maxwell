// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "Maxwell",
    platforms: [.macOS("14.2")],
    products: [
        .executable(name: "Maxwell", targets: ["Maxwell"]),
        .library(name: "MaxwellCore", targets: ["MaxwellCore"]),
    ],
    targets: [
        // Pure Swift: headphone protocol + DSP. No UI, easy to test.
        .target(name: "MaxwellCore"),
        // The menu bar app.
        .executableTarget(
            name: "Maxwell",
            dependencies: ["MaxwellCore"],
            linkerSettings: [
                .linkedFramework("IOBluetooth"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
            ]
        ),
        // Self-checks that run with only the Command Line Tools (no XCTest needed).
        .executableTarget(name: "MaxwellSelfTest", dependencies: ["MaxwellCore"]),
    ],
    swiftLanguageModes: [.v5]
)
