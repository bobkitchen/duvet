// swift-tools-version: 6.2
import PackageDescription

// Pure logic for Duvet: level maths, take naming, the take folder and the
// Natural cleaning chain.
// Foundation only. No AVFoundation, AppKit or Accelerate, so `swift test`
// runs on any platform with a Swift 6.2 toolchain.
let package = Package(
    name: "DuvetCore",
    platforms: [.macOS(.v26), .iOS(.v26)],
    products: [
        .library(name: "DuvetCore", targets: ["DuvetCore"]),
        .executable(name: "duvet-clean", targets: ["duvet-clean"])
    ],
    targets: [
        .target(name: "DuvetCore"),
        .executableTarget(name: "duvet-clean", dependencies: ["DuvetCore"]),
        .testTarget(name: "DuvetCoreTests", dependencies: ["DuvetCore"])
    ],
    swiftLanguageModes: [.v6]
)
