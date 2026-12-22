import CoreML
import DuvetCore

/// Runs DeepFilterNet 3 through Core ML for the Natural chain's noise
/// removal. The signal processing around the network is in DuvetCore's
/// `DeepFilterNet`; this file only feeds the network.
enum NoiseRemover {
    static var modelURL: URL? {
        Bundle.main.url(forResource: "DeepFilterNet3", withExtension: "mlmodelc")
    }

    enum NoiseRemoverError: LocalizedError {
        case unexpectedOutput

        var errorDescription: String? { "The noise remover gave an unexpected result." }
    }

    /// A denoiser for `NaturalChain.render`, or nil if the model is missing
    /// from the app.
    static func makeDenoiser(computeUnits: MLComputeUnits = .all) -> NaturalChain.Denoiser? {
        guard let url = modelURL else { return nil }
        return { samples, attenuationLimitDB in
            try denoise(samples, attenuationLimitDB: attenuationLimitDB, modelURL: url, computeUnits: computeUnits)
        }
    }

    static func denoise(
        _ samples: [Float],
        attenuationLimitDB: Double,
        modelURL: URL,
        computeUnits: MLComputeUnits = .all
    ) throws -> [Float] {
        let configuration = MLModelConfiguration()
        configuration.computeUnits = computeUnits
        // Predictions on one model may run at the same time.
        nonisolated(unsafe) let model = try MLModel(contentsOf: modelURL, configuration: configuration)
        return try DeepFilterNet.enhance(samples, attenuationLimitDB: attenuationLimitDB) { features in
            try predict(model, features)
        }
    }

    static func predict(_ model: MLModel, _ features: DeepFilterNet.Features) throws -> DeepFilterNet.ModelOutput {
        let frames = NSNumber(value: features.frames)
        let erb = try array(features.erb, shape: [1, 1, frames, 32])
        let spec = try array(features.spec, shape: [1, 2, frames, 96])
        let output = try model.prediction(from: MLDictionaryFeatureProvider(dictionary: [
            "feat_erb": MLFeatureValue(multiArray: erb),
            "feat_spec": MLFeatureValue(multiArray: spec),
        ]))
        guard let mask = output.featureValue(for: "erb_mask")?.multiArrayValue,
              let coefs = output.featureValue(for: "df_coefs")?.multiArrayValue
        else { throw NoiseRemoverError.unexpectedOutput }
        return DeepFilterNet.ModelOutput(mask: floats(mask), coefs: floats(coefs))
    }

    /// A half-precision array, which is what the model takes.
    private static func array(_ values: [Float], shape: [NSNumber]) throws -> MLMultiArray {
        let array = try MLMultiArray(shape: shape, dataType: .float16)
        precondition(array.count == values.count)
        array.withUnsafeMutableBufferPointer(ofType: Float16.self) { pointer, _ in
            // A new array is contiguous in row-major order.
            for i in values.indices { pointer[i] = Float16(values[i]) }
        }
        return array
    }

    /// The values in row-major order, whatever the array's strides.
    private static func floats(_ array: MLMultiArray) -> [Float] {
        MLShapedArray<Float>(converting: array).scalars
    }
}
