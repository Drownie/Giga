// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Giga",
    platforms: [.macOS("14.2")],
    products: [
        .library(name: "GigaCore", targets: ["GigaCore"]),
        .library(name: "GigaCapture", targets: ["GigaCapture"]),
        .executable(name: "GigaApp", targets: ["GigaApp"]),
    ],
    targets: [
        .target(
            name: "GigaCore",
            linkerSettings: [
                .linkedFramework("AVFoundation"),
                .linkedFramework("Foundation"),
            ]
        ),
        .target(
            name: "GigaCapture",
            dependencies: ["GigaCore"],
            linkerSettings: [
                .linkedFramework("Accelerate"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("AVFoundation"),
            ]
        ),
        .executableTarget(
            name: "GigaApp",
            dependencies: ["GigaCore", "GigaCapture"],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("Carbon"),
                .linkedFramework("UniformTypeIdentifiers"),
            ]
        ),
        .testTarget(
            name: "GigaCoreTests",
            dependencies: ["GigaCore"]
        ),
        .testTarget(
            name: "GigaCaptureTests",
            dependencies: ["GigaCapture", "GigaCore"]
        ),
    ]
)
