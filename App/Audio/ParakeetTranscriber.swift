import FluidAudio
import Foundation
import DuvetCore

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

    /// Moves each cut that could go in several places to the one where every
    /// kept word can still be heard and nothing removed can, by listening to
    /// each. Leaves them as they are if the model isn't on this Mac yet.
    func checkJoins(_ found: [EditSuggestions.Suggestion], in samples: [Float], sampleRate: Double) async -> [EditSuggestions.Suggestion] {
        guard Self.isDownloaded else { return found }
        var result = found
        for i in found.indices {
            guard let check = found[i].check else { continue }
            var best: (mistakes: Int, place: ClosedRange<Double>)?
            for place in check.places {
                let file = FileManager.default.temporaryDirectory.appendingPathComponent("join-\(UUID().uuidString).wav")
                defer { try? FileManager.default.removeItem(at: file) }
                do {
                    try WAVFile.write(check.audio(for: place, from: samples, sampleRate: sampleRate), sampleRate: sampleRate, to: file)
                    let mistakes = check.mistakes(heard: try await transcribe(file) { _ in })
                    if mistakes < best?.mistakes ?? .max { best = (mistakes, place) }
                } catch { continue }
                if best?.mistakes == 0 { break }
            }
            guard let best else { continue }
            result[i].start = best.place.lowerBound
            result[i].end = best.place.upperBound
            result[i].span = result[i].end - result[i].start
            // A word or more is lost wherever it goes: worth hearing first.
            if best.mistakes > 1 { result[i].rough = true }
        }
        return result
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
