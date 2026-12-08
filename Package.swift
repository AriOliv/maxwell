// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "Ouvido",
    platforms: [.macOS("14.2")],
    products: [
        .executable(name: "Ouvido", targets: ["Ouvido"]),
        .library(name: "OuvidoCore", targets: ["OuvidoCore"]),
    ],
    targets: [
        // Pure Swift: headphone protocol + DSP. No UI, easy to test.
        .target(name: "OuvidoCore"),
        // The menu bar app.
        .executableTarget(
            name: "Ouvido",
            dependencies: ["OuvidoCore"],
            linkerSettings: [
                .linkedFramework("IOBluetooth"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
            ]
        ),
        // Self-checks that run with only the Command Line Tools (no XCTest needed).
        .executableTarget(name: "OuvidoSelfTest", dependencies: ["OuvidoCore"]),
    ],
    swiftLanguageModes: [.v5]
)
