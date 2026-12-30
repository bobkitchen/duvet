// swift-tools-version: 6.2
import PackageDescription

// Keeps recordings and the script the same on every device, through the
// person's own iCloud. The rules are in DuvetCore (Sync/); this is the part
// that talks to CloudKit. No AppKit or UIKit, so the Mac and iPhone apps share it.
let package = Package(
    name: "DuvetSync",
    platforms: [.macOS(.v26), .iOS(.v26)],
    products: [.library(name: "DuvetSync", targets: ["DuvetSync"])],
    dependencies: [.package(path: "../DuvetCore")],
    targets: [
        .target(name: "DuvetSync", dependencies: ["DuvetCore"]),
        .testTarget(name: "DuvetSyncTests", dependencies: ["DuvetSync"])
    ],
    swiftLanguageModes: [.v6]
)
