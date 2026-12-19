import Foundation

/// The choices in the app's cleaning panel, and how they map onto the
/// chain's settings. Saved as JSON, so new fields need defaults.
public struct CleanOptions: Codable, Sendable, Equatable {
    public enum Style: String, Codable, Sendable, CaseIterable {
        /// Filters and noise removal only: the voice itself isn't re-synthesised.
        case natural
        /// Natural with NVIDIA's RE-USE removing the noise in place of
        /// DeepFilterNet. Needs the Clean model, downloaded on first use.
        case clean
        /// Natural plus Sidon, which re-creates the voice as if recorded in a
        /// studio. Needs the Studio model, downloaded on first use.
        case studio

        /// The name in cleaned copies' file names, as in "Take 1 (Studio).wav".
        public var fileLabel: String {
            switch self {
            case .natural: "Natural"
            case .clean: "Clean"
            case .studio: "Studio"
            }
        }
    }

    /// How hard compression and de-essing work.
    public enum Strength: String, Codable, Sendable, CaseIterable {
        case light, medium, strong
    }

    public enum Amount: String, Codable, Sendable, CaseIterable {
        case off, low, medium, high
    }

    public enum Loudness: String, Codable, Sendable, CaseIterable {
        /// −23 LUFS: broadcast (EBU R128), and for editors who mix the
        /// voice with music and set the final level themselves.
        case broadcast
        /// −16 LUFS: podcasts and voice messages.
        case standard
        /// −14 LUFS: louder, for phones in noisy places.
        case loud

        public var lufs: Double {
            switch self {
            case .broadcast: -23
            case .standard: -16
            case .loud: -14
            }
        }
    }

    public var style: Style = .natural
    public var strength: Strength = .medium
    public var reduceBoom: Amount = .medium
    public var reduceNoise: Amount = .medium
    public var tameEsses = true
    public var loudness: Loudness = .standard

    public init() {}

    public init(from decoder: any Decoder) throws {
        // Missing or unknown values fall back to the defaults rather than
        // losing every saved choice.
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = CleanOptions()
        style = (try? c.decode(Style.self, forKey: .style)) ?? d.style
        strength = (try? c.decode(Strength.self, forKey: .strength)) ?? d.strength
        reduceBoom = (try? c.decode(Amount.self, forKey: .reduceBoom)) ?? d.reduceBoom
        reduceNoise = (try? c.decode(Amount.self, forKey: .reduceNoise)) ?? d.reduceNoise
        tameEsses = (try? c.decode(Bool.self, forKey: .tameEsses)) ?? d.tameEsses
        loudness = (try? c.decode(Loudness.self, forKey: .loudness)) ?? d.loudness
    }

    /// One plain-ASCII line describing these choices, for file metadata
    /// such as a Broadcast WAV's coding history.
    public var summary: String {
        var parts = ["\(style.fileLabel) style", "\(strength.rawValue) strength",
                     "boom \(reduceBoom.rawValue)", "noise \(reduceNoise.rawValue)"]
        parts.append(tameEsses ? "s sounds tamed" : "s sounds left")
        parts.append("\(Int(loudness.lufs)) LUFS")
        return parts.joined(separator: ", ")
    }

    /// The chain settings these choices stand for. The defaults give
    /// `NaturalChain.Settings()` exactly.
    public var chainSettings: NaturalChain.Settings {
        var s = NaturalChain.Settings()
        if style == .studio {
            // Never all the way: some of the real voice stays in.
            switch strength {
            case .light: s.restoreMix = 0.5
            case .medium: s.restoreMix = 0.7
            case .strong: s.restoreMix = 0.85
            }
        }
        switch strength {
        case .light: s.compressionRatio = 1.8
        case .medium: s.compressionRatio = 2.5
        case .strong: s.compressionRatio = 3.5
        }
        if tameEsses {
            switch strength {
            case .light: s.deEssMaxDB = 4
            case .medium: s.deEssMaxDB = 6
            case .strong: s.deEssMaxDB = 9
            }
        } else {
            s.deEssMaxDB = 0
        }
        switch reduceBoom {
        case .off: s.boomCutDB = 0; s.dynamicBoomMaxDB = 0
        case .low: s.boomCutDB = 1.5; s.dynamicBoomMaxDB = 2
        case .medium: s.boomCutDB = 3; s.dynamicBoomMaxDB = 4
        case .high: s.boomCutDB = 5; s.dynamicBoomMaxDB = 7
        }
        switch reduceNoise {
        case .off: s.noiseReductionDB = NaturalChain.NoiseReduction.off
        case .low: s.noiseReductionDB = NaturalChain.NoiseReduction.low
        case .medium: s.noiseReductionDB = NaturalChain.NoiseReduction.medium
        case .high: s.noiseReductionDB = NaturalChain.NoiseReduction.high
        }
        s.targetLUFS = loudness.lufs
        return s
    }
}

/// Min/max outlines of audio for drawing.
public enum Waveform {
    /// One (min, max) pair per bucket, `buckets` of them spread evenly over
    /// `samples`. Empty input gives zeros.
    public static func peaks(_ samples: [Float], buckets: Int) -> [(min: Float, max: Float)] {
        guard buckets > 0 else { return [] }
        guard !samples.isEmpty else { return Array(repeating: (0, 0), count: buckets) }
        return (0..<buckets).map { b in
            let start = b * samples.count / buckets
            let end = max(start + 1, (b + 1) * samples.count / buckets)
            var lo = Float.infinity, hi = -Float.infinity
            for i in start..<min(end, samples.count) {
                lo = min(lo, samples[i])
                hi = max(hi, samples[i])
            }
            return (lo, hi)
        }
    }
}

extension Loudness {
    /// The gain in dB that brings `original` to `reference`'s loudness, for
    /// before/after comparisons where louder would otherwise sound better.
    /// Capped at `limitDB` either way; 0 if either is silent.
    public static func matchingGainDB(original: [Float], reference: [Float], sampleRate: Double, limitDB: Double = 40) -> Double {
        let a = integratedLUFS(original, sampleRate: sampleRate)
        let b = integratedLUFS(reference, sampleRate: sampleRate)
        guard a.isFinite, b.isFinite else { return 0 }
        return min(max(b - a, -limitDB), limitDB)
    }
}
