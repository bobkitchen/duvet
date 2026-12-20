import Foundation
import Synchronization
import VoiceoverCore

/// Runs both denoisers on a take once and keeps the split, so the Clean
/// style's faders can re-mix it near-instantly. The signal processing is in
/// VoiceoverCore's `VoiceSplit`; this class runs the models and remembers
/// the last few results.
final class VoiceSplitter: Sendable {
    static let shared = VoiceSplitter()

    /// Each minute of audio keeps about 70 MB, so only the latest few.
    static let keep = 3

    enum SplitError: LocalizedError {
        case modelMissing

        var errorDescription: String? {
            "Splitting voice, echo and noise needs the Clean model. Download it in the Clean style."
        }
    }

    private struct Entry {
        let key: Key
        let analysis: VoiceSplit.Analysis
    }

    private struct Key: Equatable {
        let count: Int
        let hash: UInt64
    }

    private struct State: ~Copyable {
        var entries: [Entry] = []
        var engine: ReuseEngine?
        var timings = ""
    }

    /// How long the last split's steps took, for the self-test.
    var lastTimings: String { state.withLock { $0.timings } }

    /// Held while the models run, so the same take is never split twice at
    /// once and the GPU engine is used by one caller at a time.
    private let state = Mutex(State())

    /// True if `samples` (as the denoiser gets them) are already split.
    func hasAnalysis(for samples: [Float]) -> Bool {
        let key = Self.key(samples)
        return state.withLock { s in s.entries.contains { $0.key == key } }
    }

    /// The split of `samples`, from the cache or by running both models.
    func analysis(for samples: [Float]) throws -> VoiceSplit.Analysis {
        let key = Self.key(samples)
        return try state.withLock { s in
            if let i = s.entries.firstIndex(where: { $0.key == key }) {
                let entry = s.entries.remove(at: i)
                s.entries.append(entry)
                return entry.analysis
            }
            guard CleanModel.isInstalled, let dfnURL = NoiseRemover.modelURL else { throw SplitError.modelMissing }
            let engine = try s.engine ?? ReuseEngine(weightsURL: CleanModel.weightsURL)
            s.engine = engine
            let model: ReUse.Model = { magnitude, phase, frames, bins in
                try engine.run(magnitude: magnitude, phase: phase, frames: frames, bins: bins)
            }
            // RE-USE runs on the GPU and DeepFilterNet through Core ML, so
            // they run side by side: the split takes about as long as RE-USE.
            final class Results: @unchecked Sendable {
                var voiceOnly: Result<[Float], any Error>?
                var noiseRemoved: Result<[Float], any Error>?
                var seconds = [0.0, 0.0]
            }
            let results = Results()
            let rate = CleanRenderer.sampleRate
            DispatchQueue.concurrentPerform(iterations: 2) { job in
                let start = Date()
                if job == 0 {
                    results.voiceOnly = Result { try ReUse.enhance(samples, sampleRate: rate, model: model) }
                } else {
                    results.noiseRemoved = Result { try NoiseRemover.denoise(samples, attenuationLimitDB: .infinity, modelURL: dfnURL) }
                }
                results.seconds[job] = Date().timeIntervalSince(start)
            }
            guard let voiceResult = results.voiceOnly, let noiseResult = results.noiseRemoved else { throw SplitError.modelMissing }
            let voiceOnly = try voiceResult.get(), noiseRemoved = try noiseResult.get()
            let maskStart = Date()
            let analysis = VoiceSplit.analyze(original: samples, noiseRemoved: noiseRemoved, voiceOnly: voiceOnly)
            s.timings = String(format: "RE-USE %.2f s, DeepFilterNet %.2f s (side by side), masks %.2f s",
                               results.seconds[0], results.seconds[1], Date().timeIntervalSince(maskStart))
            s.entries.append(Entry(key: key, analysis: analysis))
            if s.entries.count > Self.keep { s.entries.removeFirst(s.entries.count - Self.keep) }
            return analysis
        }
    }

    /// A denoiser for `NaturalChain.render` that mixes the split at the
    /// faders' levels, for the cleaned copy: solo is ignored.
    func denoiser(mix: CleanOptions.Mix) -> NaturalChain.Denoiser {
        let gains = mix.renderGains
        return { [self] samples, _ in
            VoiceSplit.mix(try analysis(for: samples), gains: gains)
        }
    }

    /// FNV-1a over every sample's bits: cheap next to the models, and any
    /// change to the take, its trim or the chain's input gives a new key.
    private static func key(_ samples: [Float]) -> Key {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        samples.withUnsafeBufferPointer { buffer in
            for x in buffer {
                hash = (hash ^ UInt64(x.bitPattern)) &* 0x0000_0100_0000_01b3
            }
        }
        return Key(count: samples.count, hash: hash)
    }
}
