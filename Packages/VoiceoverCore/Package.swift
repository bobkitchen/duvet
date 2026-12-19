// swift-tools-version: 6.2
import PackageDescription

// Pure logic for Voiceover: level maths, take naming and the take folder.
// Foundation only. No AVFoundation, AppKit or Accelerate, so `swift test`
// runs on any platform with a Swift 6.2 toolchain.
let package = Package(
    name: "VoiceoverCore",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "VoiceoverCore", targets: ["VoiceoverCore"])
    ],
    targets: [
        .target(name: "VoiceoverCore"),
        .testTarget(name: "VoiceoverCoreTests", dependencies: ["VoiceoverCore"])
    ],
    swiftLanguageModes: [.v6]
)
