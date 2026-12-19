import CoreML
import VoiceoverCore

/// Runs Sidon's two networks through Core ML for the Studio style. The
/// front end, chunking and blending are in VoiceoverCore's `Sidon`; this file
/// only feeds the networks.
///
/// The predictor runs best on the Neural Engine and the vocoder, whose
/// convolutions are very wide, on the GPU.
enum Restorer {
    enum RestorerError: LocalizedError {
        case unexpectedOutput

        var errorDescription: String? { "The Studio model gave an unexpected result." }
    }

    /// Loads both networks from compiled models and returns a `Sidon.Model`.
    /// Loading takes a few seconds, so make one per clean, not per run.
    static func makeModel(
        predictorURL: URL,
        vocoderURL: URL,
        predictorUnits: MLComputeUnits = .cpuAndNeuralEngine,
        vocoderUnits: MLComputeUnits = .cpuAndGPU
    ) throws -> Sidon.Model {
        let predictorConfig = MLModelConfiguration()
        predictorConfig.computeUnits = predictorUnits
        let vocoderConfig = MLModelConfiguration()
        vocoderConfig.computeUnits = vocoderUnits
        let predictor = try MLModel(contentsOf: predictorURL, configuration: predictorConfig)
        let vocoder = try MLModel(contentsOf: vocoderURL, configuration: vocoderConfig)
        let box = ModelBox(predictor: predictor, vocoder: vocoder)
        return { features in try box.run(features) }
    }

    /// MLModel is thread-safe for predictions but not marked Sendable.
    private final class ModelBox: @unchecked Sendable {
        let predictor: MLModel
        let vocoder: MLModel

        init(predictor: MLModel, vocoder: MLModel) {
            self.predictor = predictor
            self.vocoder = vocoder
        }

        func run(_ features: [Float]) throws -> [Float] {
            let input = try MLMultiArray(
                shape: [1, NSNumber(value: Sidon.framesPerRun), NSNumber(value: Sidon.featureSize)],
                dataType: .float16
            )
            precondition(input.count == features.count)
            input.withUnsafeMutableBufferPointer(ofType: Float16.self) { pointer, _ in
                for i in features.indices { pointer[i] = Float16(features[i]) }
            }
            let hidden = try predictor.prediction(from: MLDictionaryFeatureProvider(dictionary: [
                "input_features": MLFeatureValue(multiArray: input),
            ]))
            guard let features = hidden.featureValue(for: "features") else { throw RestorerError.unexpectedOutput }
            let audio = try vocoder.prediction(from: MLDictionaryFeatureProvider(dictionary: ["features": features]))
            guard let samples = audio.featureValue(for: "audio")?.multiArrayValue else { throw RestorerError.unexpectedOutput }
            return MLShapedArray<Float>(converting: samples).scalars
        }
    }
}
