import AppKit

/// The three app icons a person can pick in Settings ▸ Appearance.
///
/// Little Ghost is the bundle's own icon (the asset catalog's AppIcon, which
/// Finder and Launchpad show). The others are ICNS resources that replace
/// the Dock icon while the app runs; macOS gives a sandboxed app no way to
/// change its icon in Finder.
enum AppIconChoice: String, CaseIterable, Identifiable {
    case littleGhost, tuckedIn, undercover

    static let defaultsKey = "appIcon"

    var id: String { rawValue }

    var name: String {
        switch self {
        case .littleGhost: "Little Ghost"
        case .tuckedIn: "Tucked In"
        case .undercover: "Undercover"
        }
    }

    /// This icon's ICNS file in the bundle. Little Ghost is read from the
    /// compiled AppIcon too, so a stale system icon cache never shows here.
    private var resourceURL: URL? {
        switch self {
        case .littleGhost: Bundle.main.url(forResource: "AppIcon", withExtension: "icns")
        case .tuckedIn: Bundle.main.url(forResource: "AltIcon-TuckedIn", withExtension: "icns")
        case .undercover: Bundle.main.url(forResource: "AltIcon-Undercover", withExtension: "icns")
        }
    }

    private var customImage: NSImage? { resourceURL.flatMap(NSImage.init(contentsOf:)) }

    /// What to draw in the picker.
    var image: NSImage {
        customImage ?? NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)
    }

    static var current: AppIconChoice {
        UserDefaults.standard.string(forKey: defaultsKey).flatMap(AppIconChoice.init) ?? .littleGhost
    }

    /// Shows this icon in the Dock now.
    @MainActor func apply() {
        NSApp.applicationIconImage = customImage
    }
}
