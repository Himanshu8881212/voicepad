// swift-tools-version:6.0
import PackageDescription

// Vendored for VoicePad: the CLI and example targets are not shipped here, so they are dropped.

let package = Package(
    name: "phonon-coreml",
    platforms: [.macOS(.v15), .iOS(.v18)],
    products: [
        .library(name: "PhononCoreML", targets: ["PhononCoreML"]),
    ],
    targets: [
        .binaryTarget(name: "PhononTDT", path: "Binaries/PhononTDT.xcframework"),
        .target(name: "PhononCoreML", dependencies: ["PhononTDT"], path: "Sources/PhononCoreML"),
        .testTarget(name: "PhononCoreMLTests", dependencies: ["PhononCoreML"], path: "Tests/PhononCoreMLTests"),
    ]
)
