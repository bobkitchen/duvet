import AppKit
import Foundation

/// One-click setup for Claude Desktop: a Desktop Extension (.mcpb) that runs
/// this copy of Voiceover's connector, opened in Claude so it offers to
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
        let work = fm.temporaryDirectory.appendingPathComponent("voiceover-extension-\(UUID().uuidString)", isDirectory: true)
        let folder = work.appendingPathComponent("Voiceover", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)

        // The connector is copied in because the format asks for an entry
        // point, but Claude runs the app's own copy: it starts the app and
        // shares its sandbox group, wherever the app lives.
        let relay = AssistantHub.relayURL
        try fm.copyItem(at: relay, to: folder.appendingPathComponent("voiceover-mcp"))

        var manifest: [String: Any] = [
            "manifest_version": "0.3",
            "name": "voiceover",
            "display_name": "Voiceover",
            "version": Bundle.main.shortVersion,
            "description": "See, hear and control Voiceover: clean, trim and export your voice recordings.",
            "long_description": "Lets Claude see what Voiceover is doing, look at and listen to your takes, measure them, and use the same controls you do: cleaning, trim, one-off sounds, playback and export. Voiceover opens itself when Claude needs it.",
            "author": ["name": "Bob Kitchen", "url": "https://github.com/bobkitchen/voiceover"],
            "homepage": "https://github.com/bobkitchen/voiceover",
            "license": "MIT",
            "server": [
                "type": "binary",
                "entry_point": "voiceover-mcp",
                "mcp_config": ["command": relay.path, "args": [String]()],
            ],
            "compatibility": ["platforms": ["darwin"]],
        ]
        if let png = iconPNG() {
            try png.write(to: folder.appendingPathComponent("icon.png"))
            manifest["icon"] = "icon.png"
        }
        let json = try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try json.write(to: folder.appendingPathComponent("manifest.json"))

        // A coordinated read "for uploading" hands back the folder zipped.
        let output = work.appendingPathComponent("Voiceover.mcpb")
        var coordinationError: NSError?
        var copyError: Error?
        NSFileCoordinator().coordinate(readingItemAt: folder, options: .forUploading, error: &coordinationError) { zipped in
            do { try fm.copyItem(at: zipped, to: output) } catch { copyError = error }
        }
        if let error = coordinationError ?? copyError { throw error }
        guard fm.fileExists(atPath: output.path) else { throw Failure.couldNotPackage }
        return output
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
