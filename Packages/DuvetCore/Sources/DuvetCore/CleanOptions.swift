import Foundation

/// The choices in the app's cleaning panel, and how they map onto the
/// chain's settings. Saved as JSON, so new fields need defaults.
public struct CleanOptions: Codable, Sendable, Equatable {
    public enum Style: String, Codable, Sendable, CaseIterable {
        /// Filters and noise removal only: the voice itself isn't re-synthesised.
        case natural
        /// Natural with NVIDIA's RE-USE removing the noise in place of
        /// DeepFilterNet. Shown as "Deep". Needs its model, downloaded on first use.
        case clean

        /// The name in cleaned copies' file names, as in "Take 1 (Deep).wav".
        public var fileLabel: String {
            switch self {
            case .natural: "Natural"
            case .clean: "Deep"
            }
        }

        /// The Studio style was taken out (its rebuilt voice got words
        /// wrong); settings saved with it use Deep, which also removes echo.
        static func decode(_ c: KeyedDecodingContainer<CodingKeys>) -> Style? {
            guard let raw = try? c.decode(String.self, forKey: .style) else { return nil }
            return raw == "studio" ? .clean : Style(rawValue: raw)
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
    /// The background noise level in steps, as it was before the slider.
    /// Both styles use `mix.noise` now; this reads and sets it.
    public var reduceNoise: Amount {
        get {
            switch -mix.noise.levelDB {
            case ..<6: .off
            case ..<18: .low
            case ..<42: .medium
            default: .high
            }
        }
        set { mix.noise.levelDB = Mix(reduction: newValue).noise.levelDB }
    }
    /// How much to soften "s" sounds: 0 is off, 1 the most. 0.5 is what
    /// the old on switch gave at Medium strength.
    public var esses: Double = 0.5 {
        didSet { if !(0...1).contains(esses) { esses = min(max(esses, 0), 1) } }
    }
    /// Whether "s" sounds are softened at all. Turning it on gives the
    /// usual amount.
    public var tameEsses: Bool {
        get { esses > 0 }
        set { esses = newValue ? (esses > 0 ? esses : 0.5) : 0 }
    }
    public var loudness: Loudness = .standard
    /// The Voice, Room echo and Background noise levels. Natural can only
    /// turn down the noise, so it ignores the other two.
    public var mix = Mix()
    /// Turn down a sharp, harsh tone, as much as the recording needs.
    public var softenTone = true
    /// Soften mouth clicks (lip smacks, tongue clicks).
    public var removeClicks = false

    public init() {}

    enum CodingKeys: String, CodingKey {
        case style, strength, reduceBoom, reduceNoise, esses, tameEsses, loudness, mix, removeClicks, softenTone
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(style, forKey: .style)
        try c.encode(strength, forKey: .strength)
        try c.encode(reduceBoom, forKey: .reduceBoom)
        try c.encode(esses, forKey: .esses)
        // For older versions of the app reading these settings.
        try c.encode(tameEsses, forKey: .tameEsses)
        try c.encode(loudness, forKey: .loudness)
        try c.encode(mix, forKey: .mix)
        try c.encode(removeClicks, forKey: .removeClicks)
        try c.encode(softenTone, forKey: .softenTone)
    }

    public init(from decoder: any Decoder) throws {
        // Missing or unknown values fall back to the defaults rather than
        // losing every saved choice.
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = CleanOptions()
        style = Style.decode(c) ?? d.style
        strength = (try? c.decode(Strength.self, forKey: .strength)) ?? d.strength
        reduceBoom = (try? c.decode(Amount.self, forKey: .reduceBoom)) ?? d.reduceBoom
        if let saved = try? c.decode(Double.self, forKey: .esses) {
            esses = saved
        } else if (try? c.decode(Bool.self, forKey: .tameEsses)) == false {
            esses = 0
        } else {
            // Saved with the old switch: keep the amount Strength gave it.
            esses = switch strength {
            case .light: 1.0 / 3
            case .medium: 0.5
            case .strong: 0.75
            }
        }
        loudness = (try? c.decode(Loudness.self, forKey: .loudness)) ?? d.loudness
        removeClicks = (try? c.decode(Bool.self, forKey: .removeClicks)) ?? d.removeClicks
        softenTone = (try? c.decode(Bool.self, forKey: .softenTone)) ?? d.softenTone
        // Written until both styles shared the noise slider. Natural went by
        // it; Deep only did before it had faders.
        let steps = try? c.decode(Amount.self, forKey: .reduceNoise)
        if let saved = try? c.decode(Mix.self, forKey: .mix) {
            mix = saved
            if style == .natural, let steps { reduceNoise = steps }
        } else if let steps {
            if style == .clean { mix = Mix(reduction: steps) } else { reduceNoise = steps }
        }
    }

    /// One plain-ASCII line describing these choices, for file metadata
    /// such as a Broadcast WAV's coding history.
    public var summary: String {
        var parts = ["\(style.fileLabel) style", "\(strength.rawValue) strength", "boom \(reduceBoom.rawValue)"]
        if style == .clean {
            parts.append(contentsOf: VoiceSplit.Part.allCases.map { "\($0.rawValue) \(mix.summary(for: $0))" })
        } else {
            parts.append("noise \(mix.summary(for: .noise))")
        }
        parts.append(tameEsses ? "s sounds softened \(Int((esses * 100).rounded()))%" : "s sounds left")
        if softenTone { parts.append("harsh tone softened if needed") }
        if removeClicks { parts.append("mouth clicks softened") }
        parts.append("\(Int(loudness.lufs)) LUFS")
        return parts.joined(separator: ", ")
    }

    /// The chain settings these choices stand for. The defaults give
    /// `NaturalChain.Settings()` exactly.
    public var chainSettings: NaturalChain.Settings {
        var s = NaturalChain.Settings()
        switch strength {
        case .light: s.compressionRatio = 1.8
        case .medium: s.compressionRatio = 2.5
        case .strong: s.compressionRatio = 3.5
        }
        // Up to 12 dB off the "s" band; past three quarters it also starts
        // catching softer "s" sounds.
        s.deEssMaxDB = esses * 12
        s.deEssOffsetDB = esses <= 0.75 ? 5 : 5 - (esses - 0.75) * 12
        switch reduceBoom {
        case .off: s.boomCutDB = 0; s.dynamicBoomMaxDB = 0
        case .low: s.boomCutDB = 1.5; s.dynamicBoomMaxDB = 2
        case .medium: s.boomCutDB = 3; s.dynamicBoomMaxDB = 4
        case .high: s.boomCutDB = 5; s.dynamicBoomMaxDB = 7
        }
        // At the bottom the slider takes out all the noise remover can.
        let noise = mix.noise
        s.noiseReductionDB = noise.muted || noise.levelDB <= Mix.offDB ? NaturalChain.NoiseReduction.high : -noise.levelDB
        if style == .clean {
            // The split runs unless every fader is at 0 dB, which would give
            // back the original anyway. Its own gains replace this amount.
            s.noiseReductionDB = mix.isUnity ? NaturalChain.NoiseReduction.off : NaturalChain.NoiseReduction.high
        }
        s.targetLUFS = loudness.lufs
        // Loud asks for a denser sound, so it may limit harder.
        if loudness == .loud { s.maxLimitingDB = 6 }
        s.declick = removeClicks
        s.harshMaxDB = softenTone ? NaturalChain.Settings().harshMaxDB : 0
        return s
    }
}

extension CleanOptions {
    /// Levels for the three parts of `VoiceSplit`: one slider each. Mute,
    /// Solo and Link are no longer offered; settings saved with them are
    /// folded into plain levels when read, so nothing hidden changes a take.
    public struct Mix: Codable, Sendable, Equatable {
        public struct Fader: Codable, Sendable, Equatable {
            /// 0 at most; `Mix.offDB` or lower is off.
            public var levelDB: Double
            public var muted = false
            public var solo = false

            public init(levelDB: Double, muted: Bool = false, solo: Bool = false) {
                self.levelDB = levelDB
                self.muted = muted
                self.solo = solo
            }

            public init(from decoder: any Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                levelDB = Mix.clamp((try? c.decode(Double.self, forKey: .levelDB)) ?? 0)
                muted = (try? c.decode(Bool.self, forKey: .muted)) ?? false
                solo = (try? c.decode(Bool.self, forKey: .solo)) ?? false
            }
        }

        /// The bottom of a fader: off, as if −∞ dB.
        public static let offDB = -60.0
        /// Where Room echo and Background noise start: as much as the old
        /// Medium noise setting removed.
        public static let defaultReductionDB = -24.0

        public var voice = Fader(levelDB: 0)
        public var echo = Fader(levelDB: defaultReductionDB)
        public var noise = Fader(levelDB: defaultReductionDB)
        /// Room echo and Background noise move together. Off, and no longer
        /// offered: each slider does what its label says.
        public var linked = false

        public init() {}

        /// The faders matching the noise setting from before the split.
        public init(reduction: Amount) {
            let db: Double = switch reduction {
            case .off: 0
            case .low: -12
            case .medium: Self.defaultReductionDB
            case .high: Self.offDB
            }
            echo.levelDB = db
            noise.levelDB = db
        }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let d = Mix()
            voice = (try? c.decode(Fader.self, forKey: .voice)) ?? d.voice
            echo = (try? c.decode(Fader.self, forKey: .echo)) ?? d.echo
            noise = (try? c.decode(Fader.self, forKey: .noise)) ?? d.noise
            linked = false
            // Fold the old Mute and Solo into levels. A muted part is off;
            // while parts were soloed only those played, but solo was for
            // listening, so it's dropped.
            for part in VoiceSplit.Part.allCases {
                if self[part].muted { self[part].levelDB = Self.offDB }
                self[part].muted = false
                self[part].solo = false
            }
        }

        public subscript(part: VoiceSplit.Part) -> Fader {
            get {
                switch part {
                case .voice: voice
                case .echo: echo
                case .noise: noise
                }
            }
            set {
                switch part {
                case .voice: voice = newValue
                case .echo: echo = newValue
                case .noise: noise = newValue
                }
            }
        }

        static func clamp(_ db: Double) -> Double {
            db.isNaN ? 0 : min(0, max(offDB, db))
        }

        /// Sets a level. With Link on, moving Room echo or Background noise
        /// moves the other by as much, each stopping at the ends.
        public mutating func setLevel(_ db: Double, for part: VoiceSplit.Part) {
            let new = Self.clamp(db)
            if linked, part != .voice {
                let delta = new - self[part].levelDB
                let other: VoiceSplit.Part = part == .echo ? .noise : .echo
                self[other].levelDB = Self.clamp(self[other].levelDB + delta)
            }
            self[part].levelDB = new
        }

        /// The linear gain a part gets, with Mute and Solo applied: while
        /// any part is soloed, only soloed parts play.
        public func gain(_ part: VoiceSplit.Part) -> Float {
            let fader = self[part]
            let soloing = VoiceSplit.Part.allCases.contains { self[$0].solo }
            if fader.muted || (soloing && !fader.solo) || fader.levelDB <= Self.offDB { return 0 }
            return Float(pow(10, fader.levelDB / 20))
        }

        public var gains: VoiceSplit.Gains {
            VoiceSplit.Gains(voice: gain(.voice), echo: gain(.echo), noise: gain(.noise))
        }

        /// Every part at full level: the split would change nothing.
        /// The gains a cleaned copy is made with. Solo is for listening: it
        /// never decides what's in the file, so soloing a part set to Off
        /// can't produce a silent copy. Mute and the faders still count.
        public var renderGains: VoiceSplit.Gains {
            var unsoloed = self
            for part in VoiceSplit.Part.allCases { unsoloed[part].solo = false }
            return unsoloed.gains
        }

        public var isUnity: Bool { gains == .unity }

        /// What the faders take away: none of the voice, and the share of
        /// echo and noise that isn't kept. For hearing what's removed.
        public var removedGains: VoiceSplit.Gains {
            let kept = renderGains
            return VoiceSplit.Gains(voice: 0, echo: 1 - kept.echo, noise: 1 - kept.noise)
        }

        /// "0 dB", "-24 dB", "off", "muted", in plain ASCII for metadata.
        public func summary(for part: VoiceSplit.Part) -> String {
            let fader = self[part]
            if fader.muted { return "muted" }
            if fader.levelDB <= Self.offDB { return "off" }
            let db = Int(fader.levelDB.rounded())
            return (fader.solo ? "solo " : "") + "\(db) dB"
        }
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
