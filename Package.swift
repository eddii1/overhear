// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Overhear",
    platforms: [.macOS("15.0")],
    targets: [
        // Vendored subset of soniqo/speech-swift: Parakeet TDT v3 (CoreML) and audio capture.
        .target(
            name: "SpeechKit",
            path: "Sources/SpeechKit",
            exclude: ["LICENSE-speech-swift"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "Overhear",
            dependencies: ["SpeechKit"],
            path: "Sources/Overhear",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "OverhearTests",
            dependencies: ["Overhear"],
            path: "Tests/OverhearTests",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
