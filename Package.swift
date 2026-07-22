// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "smb-dedup",
    platforms: [
        .macOS(.v13)
    ],
    targets: [
        // Vendored official BLAKE3 C implementation (CC0 / Apache-2.0).
        // On Apple Silicon it auto-selects the NEON implementation.
        .target(
            name: "cblake3",
            path: "Sources/cblake3",
            publicHeadersPath: "include"
        ),
        // Core library: hashing, scanning, dedup engine, SMB connector, reporting, CLI logic.
        .target(
            name: "SMBDedupCore",
            dependencies: ["cblake3"],
            path: "Sources/SMBDedupCore"
        ),
        // Thin executable entry point.
        .executableTarget(
            name: "smbdedup",
            dependencies: ["SMBDedupCore"],
            path: "Sources/smbdedup"
        ),
        // Dependency-free self-verification (works without full Xcode / XCTest).
        .executableTarget(
            name: "smoketest",
            dependencies: ["SMBDedupCore"],
            path: "Sources/smoketest"
        ),
        // GUI app (SwiftUI). Product name "SMBDedup" maps to the .app executable.
        // Info.plist is excluded here; build-app.sh copies it into the bundle.
        // GUI uses Swift 5 language mode to avoid strict-concurrency friction with
        // ObservableObject (the scan logic is simple synchronous calls off the main actor).
        .executableTarget(
            name: "SMBDedup",
            dependencies: ["SMBDedupCore"],
            path: "Sources/SMBDedupApp",
            exclude: ["Info.plist"]
        ),
        .testTarget(
            name: "smbdedupTests",
            dependencies: ["SMBDedupCore"],
            path: "Tests/smbdedupTests"
        )
    ],
    // Force Swift 5 language mode for ALL targets. The Swift 6.4 toolchain
    // ignores per-target `swiftLanguageMode(.v5)`, which broke the GUI build
    // (strict-concurrency data-race errors on the ObservableObject scan logic).
    swiftLanguageModes: [.v5]
)
