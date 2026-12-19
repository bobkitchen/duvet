// swift-tools-version: 6.2
import PackageDescription

// Pure logic for Voiceover: level maths, take naming, the take folder and the
// Natural cleaning chain.
// Foundation only. No AVFoundation, AppKit or Accelerate, so `swift test`
// runs on any platform with a Swift 6.2 toolchain.
let package = Package(
    name: "VoiceoverCore",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "VoiceoverCore", targets: ["VoiceoverCore"]),
        .executable(name: "voiceover-clean", targets: ["voiceover-clean"])
    ],
    targets: [
        .target(name: "VoiceoverCore"),
        .executableTarget(name: "voiceover-clean", dependencies: ["VoiceoverCore"]),
        .testTarget(name: "VoiceoverCoreTests", dependencies: ["VoiceoverCore"])
    ],
    swiftLanguageModes: [.v6]
)
