import AppKit
import Foundation

/// One-click setup for Claude Desktop: a Desktop Extension (.mcpb) that runs
/// this copy of Duvet's connector, opened in Claude so it offers to
/// install it. Made on the spot, so it points at wherever the app is.
enum ClaudeDesktopExtension {
    static let bundleID = "com.anthropic.claudefordesktop"

    static var claudeURL: URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
    }

    enum Failure: LocalizedError {
        case noClaude, couldNotPackage
        var errorDescription: String? {
            switch self {
            case .noClaude: "Claude isn't installed. Get it from claude.ai/download, then try again."
            case .couldNotPackage: "The extension couldn't be made."
            }
        }
    }

    /// The app's version with the time as its last part: always newer than
    /// the extension Claude already has, so setting up again replaces it.
    static func version(at date: Date) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(identifier: "UTC")
        format.dateFormat = "yyyyMMddHHmm"
        return Bundle.main.shortVersion.split(separator: ".").prefix(2).joined(separator: ".") + "." + format.string(from: date)
    }

    /// Brings Claude forward.
    @MainActor
    static func openClaude() {
        guard let claude = claudeURL else { return }
        NSWorkspace.shared.openApplication(at: claude, configuration: NSWorkspace.OpenConfiguration())
    }

    /// Makes the extension and opens it in Claude.
    @MainActor
    static func install() async throws {
        guard let claude = claudeURL else { throw Failure.noClaude }
        let file = try make()
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        _ = try await NSWorkspace.shared.open([file], withApplicationAt: claude, configuration: configuration)
    }

    @MainActor
    static func make() throws -> URL {
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("duvet-extension-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)

        // Claude runs the connector inside the app itself (mcp_config's
        // command), so it's always this version and shares its sandbox group,
        // wherever the app lives. The format still asks for an executable
        // entry point, so the bundle holds a two-line launcher that points
        // at the same place, not a copy of the connector: no code leaves
        // the app (App Store guideline 2.4.5).
        let relay = AssistantHub.relayURL
        var entries = [ZipWriter.Entry(name: "duvet-mcp", data: launcher(for: relay), executable: true)]

        var manifest: [String: Any] = [
            "manifest_version": "0.3",
            "name": "duvet",
            "display_name": "Duvet",
            "version": version(at: Date()),
            "description": "See, hear and control Duvet: clean, trim and export your voice recordings.",
            "long_description": "Lets Claude see what Duvet is doing, look at and listen to your recordings, measure them, and use the same controls you do: cleaning, trim, one-off sounds, playback and export. Claude uses it only when you ask about Duvet, and never opens it.",
            "author": ["name": "Bob Kitchen", "url": "https://github.com/bobkitchen/duvet"],
            "homepage": "https://github.com/bobkitchen/duvet",
            "license": "MIT",
            "server": [
                "type": "binary",
                "entry_point": "duvet-mcp",
                "mcp_config": ["command": relay.path, "args": [String]()],
            ],
            "compatibility": ["platforms": ["darwin"]],
        ]
        if let png = iconPNG() {
            entries.append(ZipWriter.Entry(name: "icon.png", data: png))
            manifest["icon"] = "icon.png"
        }
        let json = try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        entries.insert(ZipWriter.Entry(name: "manifest.json", data: json), at: 0)

        // manifest.json must sit at the top of the archive.
        let output = work.appendingPathComponent("Duvet.mcpb")
        try ZipWriter.write(entries, to: output)
        guard fm.fileExists(atPath: output.path) else { throw Failure.couldNotPackage }
        return output
    }

    /// A shell script that runs the connector inside the app.
    static func launcher(for relay: URL) -> Data {
        let quoted = "'" + relay.path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        return Data("#!/bin/sh\n# Runs Duvet's connector, inside the app.\nexec \(quoted) \"$@\"\n".utf8)
    }

    @MainActor
    private static func iconPNG() -> Data? {
        let image = NSApp.applicationIconImage ?? NSImage()
        let size = NSSize(width: 256, height: 256)
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 256, pixelsHigh: 256, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(origin: .zero, size: size))
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }
}
