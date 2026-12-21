import Foundation

/// The Clean style's model: NVIDIA NemotronLabs RE-USE, 38.6 MB of weights
/// under the OpenMDW-1.1 licence (bundled as `RE-USE-LICENSE.txt` and kept
/// next to the weights). Downloaded on first use; `ReuseEngine` runs it.
enum CleanModel {
    static let folder: URL = URL.applicationSupportDirectory
        .appendingPathComponent("Models", isDirectory: true)
        .appendingPathComponent("NVIDIA-RE-USE", isDirectory: true)
    static var weightsURL: URL { folder.appendingPathComponent("model.safetensors") }
    static var licenseURL: URL? { Bundle.main.url(forResource: "RE-USE-LICENSE", withExtension: "txt") }

    static let spec = DownloadedModel.Spec(
        name: "RE-USE",
        folder: folder,
        repository: "nvidia/NVIDIA-NemotronLabs-RE-USE",
        revision: "31f82f2efad1095034492f236e8dac9239ba713b",
        files: [
            .init(path: "LICENSE", size: 3_211,
                  sha256: "a3d882953f026d3e2fdd57842d9c522c8320d4c0388af2278bcf4d438d255a2c"),
            .init(path: "model.safetensors", size: 38_592_940,
                  sha256: "06badaf4029b297f97f7fe48d62990b48d5482608210df577354e0d4e0ed70e1"),
        ],
        installedPaths: ["model.safetensors", "LICENSE"],
        prepare: { staging in staging })

    static var isInstalled: Bool { spec.isInstalled }
}

/// The Studio style's model (Sidon, about 430 MB) from before that style
/// was taken out.
enum RetiredStudioModel {
    static let folder: URL = URL.applicationSupportDirectory
        .appendingPathComponent("Models", isDirectory: true)
        .appendingPathComponent("Sidon-v0.1-int8", isDirectory: true)

    /// Deletes the model if an older version of the app downloaded it.
    static func remove() {
        guard FileManager.default.fileExists(atPath: folder.path) else { return }
        try? FileManager.default.removeItem(at: folder)
    }
}
