import CoreML
import Foundation

/// The Studio style's model: Sidon v0.1, the 8-bit Core ML conversion
/// `aufklarer/Sidon-CoreML`, about 430 MB. Downloaded on first use and
/// compiled for this Mac (see `DownloadedModel`).
enum StudioModel {
    static let folder: URL = URL.applicationSupportDirectory
        .appendingPathComponent("Models", isDirectory: true)
        .appendingPathComponent("Sidon-v0.1-int8", isDirectory: true)
    static var predictorURL: URL { folder.appendingPathComponent("Sidon-Predictor.mlmodelc") }
    static var vocoderURL: URL { folder.appendingPathComponent("Sidon-Vocoder.mlmodelc") }

    static let spec = DownloadedModel.Spec(
        name: "Sidon",
        folder: folder,
        repository: "aufklarer/Sidon-CoreML",
        revision: "2114fb771ebce9ae929b8cb93c08e75b7d149901",
        files: [
            .init(path: "int8/Sidon-Predictor.mlpackage/Manifest.json", size: 617,
                  sha256: "f2e37ab5f369000a069c16e686624621b519840695b147af0dd28d2cac8debeb"),
            .init(path: "int8/Sidon-Predictor.mlpackage/Data/com.apple.CoreML/model.mlmodel", size: 223_879,
                  sha256: "b445bce0306ba322e84e130ff2c91eea8765ae95c5af26272c6e26e6a7bb4300"),
            .init(path: "int8/Sidon-Predictor.mlpackage/Data/com.apple.CoreML/weights/weight.bin", size: 321_345_536,
                  sha256: "1cd544698e71d13d29701ee2ce8a61a85f19797081e16184c5ae27a04bea9f17"),
            .init(path: "int8/Sidon-Vocoder.mlpackage/Manifest.json", size: 617,
                  sha256: "523ea654bb5dd2dc61120c8fa18d135473bf32fc2f991f97f340d9076acd85a1"),
            .init(path: "int8/Sidon-Vocoder.mlpackage/Data/com.apple.CoreML/model.mlmodel", size: 97_258,
                  sha256: "a124270a84d3570575e43d66260600526f92b8a80f49eead3e8053e4a6ec407d"),
            .init(path: "int8/Sidon-Vocoder.mlpackage/Data/com.apple.CoreML/weights/weight.bin", size: 104_899_040,
                  sha256: "90bb3483aa8fec62a366eac787936b7699f31d13b3a629b6ec1b84bd678c4f25"),
        ],
        installedPaths: ["Sidon-Predictor.mlmodelc", "Sidon-Vocoder.mlmodelc"],
        prepare: { staging in
            // Compile each package for this Mac.
            let fm = FileManager.default
            let compiledFolder = staging.appendingPathComponent("compiled", isDirectory: true)
            try fm.createDirectory(at: compiledFolder, withIntermediateDirectories: true)
            for name in ["Sidon-Predictor", "Sidon-Vocoder"] {
                try Task.checkCancellation()
                let package = staging.appendingPathComponent("int8/\(name).mlpackage")
                let compiled = try await MLModel.compileModel(at: package)
                try fm.moveItem(at: compiled, to: compiledFolder.appendingPathComponent("\(name).mlmodelc"))
            }
            return compiledFolder
        })

    static var isInstalled: Bool { spec.isInstalled }
}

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
