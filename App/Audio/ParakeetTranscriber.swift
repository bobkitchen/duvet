import FluidAudio
import Foundation
import VoiceoverCore

/// NVIDIA's Parakeet TDT 0.6B v3, run on this Mac through FluidAudio. Its
/// word times follow the audio closely (Apple's transcriber stretches words
/// over pauses and "uhhh"s), and it keeps repeated words and most fillers.
/// The model is downloaded from Hugging Face the first time it's needed.
actor ParakeetTranscriber {
    static let shared = ParakeetTranscriber()

    private var manager: AsrManager?

    /// Whether the model is already on this Mac.
    nonisolated static var isDownloaded: Bool {
        AsrModels.modelsExist(at: AsrModels.defaultCacheDirectory(for: .v3), version: .v3)
    }

    /// The words of the file at `url`, with times in seconds from its start.
    /// `progress` reports the first-time download, from 0 to 1.
    func transcribe(_ url: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> [WordCheck.Word] {
        let asr = try await ready(progress: progress)
        var state = TdtDecoderState.make(decoderLayers: await asr.decoderLayerCount)
        let result = try await asr.transcribe(url, decoderState: &state)
        let tokens = (result.tokenTimings ?? []).map {
            WordCheck.Token(text: $0.token, start: $0.startTime, end: $0.endTime)
        }
        return WordCheck.words(from: tokens)
    }

    private func ready(progress: @escaping @Sendable (Double) -> Void) async throws -> AsrManager {
        if let manager { return manager }
        let models = try await AsrModels.downloadAndLoad(version: .v3) { update in
            progress(update.fractionCompleted)
        }
        let asr = AsrManager(config: .default)
        try await asr.loadModels(models)
        manager = asr
        return asr
    }
}
