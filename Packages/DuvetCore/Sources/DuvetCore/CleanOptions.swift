import Foundation

/// How a recording is cleaned, and how that maps onto the chain's settings.
/// The app shows two of these, Background noise and Voice, and works the
/// rest out by itself; assistants can still set each one (see `setByHand`).
/// Saved as JSON, so new fields need defaults.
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

    /// How far loud and quiet words are evened out, in steps (see `evenness`).
    public enum Strength: String, Codable, Sendable, CaseIterable {
        case off, light, medium, strong
    }

    public enum Amount: String, Codable, Sendable, CaseIterable {
        case off, low, medium, high
    }

    public enum BoomCut: String, Codable, Sendable, CaseIterable {
        /// As much as it takes to level the boom (see `Boom.automatic`).
        case automatic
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
    /// The Even out volume slider: how far loud and quiet words are brought
    /// together, from 0 (off) to 1.
    public var evenness = 0.0 {
        didSet { if !(0...1).contains(evenness) { evenness = min(max(evenness, 0), 1) } }
    }
    /// `evenness` in steps, as it was before the slider.
    public var strength: Strength {
        get {
            switch evenness {
            case ...0: .off
            case ..<0.45: .light
            case ..<0.8: .medium
            default: .strong
            }
        }
        set { evenness = Self.evenness(for: newValue) }
    }
    static func evenness(for strength: Strength) -> Double {
        switch strength {
        case .off: 0
        case .light: 0.32
        case .medium: 0.6
        case .strong: 1
        }
    }
    /// The Bass slider: less below 0, more above, from -1 to 1.
    public var bass = 0.0 {
        didSet { if !(-1...1).contains(bass) { bass = min(max(bass, -1), 1) } }
    }
    /// Off, because a cut big enough to hear takes the body of the voice
    /// with it. For rooms that boom badly.
    public var reduceBoom: BoomCut = .off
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
    /// How much to soften "s" sounds: 0 is off, 1 the most. It follows Tone
    /// until it's set by itself.
    public var esses: Double = 0 {
        didSet {
            if !(0...1).contains(esses) { esses = min(max(esses, 0), 1) }
            essesAreSeparate = abs(esses - Self.details(forTone: tone).esses) > 0.005
        }
    }
    /// True once "s" sounds were set by themselves, so Tone leaves them be.
    public private(set) var essesAreSeparate = false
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
    /// The Treble slider: softer below 0, crisper above, from -1 to 1. It sets
    /// `harshness`, `esses` and `clarity` (see `setTone`).
    public private(set) var tone = 0.0
    /// The softer half of Tone, from 0.5 (none) to 1.
    public private(set) var harshness = 0.5
    /// The crisper half of Tone, from 0 (none) to 1.
    public private(set) var clarity = 0.0
    /// Whether a voice that's measured to be harsh is softened, whatever
    /// Tone is set to.
    public var softenTone = false
    /// True once room echo was set by itself, so Background leaves it be.
    public private(set) var echoIsSeparate = false
    /// Soften mouth clicks (lip smacks, tongue clicks).
    public var removeClicks = false
    /// Whether breaths between phrases are turned down (see `Breaths`).
    public var softenBreaths = true

    public init() {}

    enum CodingKeys: String, CodingKey {
        case style, strength, evenness, bass, boom, reduceBoom, reduceNoise, esses, tameEsses, loudness, mix, removeClicks, softenBreaths, softenTone, tone, harshness, clarity, essesAreSeparate, echoIsSeparate, toneVersion
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(style, forKey: .style)
        try c.encode(evenness, forKey: .evenness)
        try c.encode(bass, forKey: .bass)
        // For older versions of the app reading these settings.
        try c.encode(strength, forKey: .strength)
        try c.encode(reduceBoom, forKey: .boom)
        // For older versions of the app reading these settings.
        try c.encode(reduceBoom == .automatic ? .medium : reduceBoom, forKey: .reduceBoom)
        try c.encode(esses, forKey: .esses)
        // For older versions of the app reading these settings.
        try c.encode(tameEsses, forKey: .tameEsses)
        try c.encode(loudness, forKey: .loudness)
        try c.encode(mix, forKey: .mix)
        try c.encode(removeClicks, forKey: .removeClicks)
        try c.encode(softenBreaths, forKey: .softenBreaths)
        try c.encode(softenTone, forKey: .softenTone)
        try c.encode(tone, forKey: .tone)
        try c.encode(harshness, forKey: .harshness)
        try c.encode(clarity, forKey: .clarity)
        try c.encode(essesAreSeparate, forKey: .essesAreSeparate)
        try c.encode(echoIsSeparate, forKey: .echoIsSeparate)
        try c.encode(2, forKey: .toneVersion)
    }

    public init(from decoder: any Decoder) throws {
        // Missing or unknown values fall back to the defaults rather than
        // losing every saved choice.
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = CleanOptions()
        style = Style.decode(c) ?? d.style
        loudness = (try? c.decode(Loudness.self, forKey: .loudness)) ?? d.loudness
        removeClicks = (try? c.decode(Bool.self, forKey: .removeClicks)) ?? d.removeClicks
        softenBreaths = (try? c.decode(Bool.self, forKey: .softenBreaths)) ?? d.softenBreaths
        func amount(_ key: CodingKeys, in range: ClosedRange<Double>) -> Double? {
            (try? c.decode(Double.self, forKey: key)).map { min(max($0, range.lowerBound), range.upperBound) }
        }
        // Until the voice kept its own tone, these were set against a sound
        // that took a lot out of it, so they start again.
        if (try? c.decode(Int.self, forKey: .toneVersion)) != nil {
            // In steps until it had a slider.
            let step = (try? c.decode(Strength.self, forKey: .strength)).map(Self.evenness(for:))
            evenness = amount(.evenness, in: 0...1) ?? step ?? d.evenness
            bass = amount(.bass, in: -1...1) ?? d.bass
            reduceBoom = (try? c.decode(BoomCut.self, forKey: .boom)) ?? d.reduceBoom
            tone = amount(.tone, in: -1...1) ?? d.tone
            let own = Self.details(forTone: tone)
            harshness = amount(.harshness, in: 0.5...1) ?? own.harshness
            clarity = amount(.clarity, in: 0...1) ?? own.clarity
            softenTone = (try? c.decode(Bool.self, forKey: .softenTone)) ?? d.softenTone
            esses = amount(.esses, in: 0...1) ?? own.esses
            essesAreSeparate = (try? c.decode(Bool.self, forKey: .essesAreSeparate)) ?? (abs(esses - own.esses) > 0.005)
        }
        // Written until both styles shared the noise slider. Natural went by
        // it; Deep only did before it had faders.
        let steps = try? c.decode(Amount.self, forKey: .reduceNoise)
        if let saved = try? c.decode(Mix.self, forKey: .mix) {
            mix = saved
            if style == .natural, let steps { reduceNoise = steps }
        } else if let steps {
            if style == .clean { mix = Mix(reduction: steps) } else { reduceNoise = steps }
        }
        let differ = abs(mix.noise.levelDB - mix.echo.levelDB) > 0.05
        if let saved = try? c.decode(Bool.self, forKey: .echoIsSeparate) {
            echoIsSeparate = saved
        } else if style == .clean {
            echoIsSeparate = differ
        } else if differ {
            // Fast can't hear echo, so it was never set apart on purpose.
            mix.echo.levelDB = mix.noise.levelDB
        }
    }

    /// One plain-ASCII line describing these choices, for file metadata
    /// such as a Broadcast WAV's coding history.
    public var summary: String {
        var parts = ["\(style.fileLabel) style", evenness == 0 ? "volume left uneven" : "volume evened out \(Int((evenness * 100).rounded()))%", "boom \(reduceBoom.rawValue)"]
        if bass != 0 { parts.append("bass \(Int((bass * 100).rounded()))%") }
        if style == .clean {
            parts.append(contentsOf: VoiceSplit.Part.allCases.map { "\($0.rawValue) \(mix.summary(for: $0))" })
        } else {
            parts.append("noise \(mix.summary(for: .noise))")
        }
        parts.append(tameEsses ? "s sounds softened \(Int((esses * 100).rounded()))%" : "s sounds left")
        if harshness > 0.5 {
            parts.append("tone softened")
        } else if softenTone {
            parts.append("harsh tone softened if needed")
        } else {
            parts.append("harsh tone left")
        }
        if clarity > 0 { parts.append("clarity \(Int((clarity * 100).rounded()))%") }
        if removeClicks { parts.append("mouth clicks softened") }
        if !softenBreaths { parts.append("breaths left") }
        parts.append("\(Int(loudness.lufs)) LUFS")
        return parts.joined(separator: ", ")
    }

    /// The chain settings these choices stand for. The defaults give
    /// `NaturalChain.Settings()` exactly.
    public var chainSettings: NaturalChain.Settings {
        var s = NaturalChain.Settings()
        s.compressionRatio = 1 + 2.5 * evenness
        s.compressionReachDB = evenness * Self.furthestReachDB
        s.bassDB = bass * (bass < 0 ? Self.leanestDB : Self.fullestDB)
        // Up to 12 dB off the "s" band; past three quarters it also starts
        // catching softer "s" sounds.
        s.deEssMaxDB = esses * 12
        s.deEssOffsetDB = esses <= 0.75 ? 5 : 5 - (esses - 0.75) * 12
        s.automaticBoom = reduceBoom == .automatic
        switch reduceBoom {
        case .automatic: break
        case .off: s.boomCutDB = 0; s.dynamicBoomMaxDB = 0
        case .low: s.boomCutDB = 3; s.boomFurtherDB = -2; s.dynamicBoomMaxDB = 2
        case .medium: s.boomCutDB = 6; s.boomFurtherDB = 0; s.dynamicBoomMaxDB = 4
        case .high: s.boomCutDB = 10; s.boomFurtherDB = 3; s.dynamicBoomMaxDB = 7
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
        s.breathCutDB = softenBreaths ? Breaths.usualCutDB : 0
        s.harshMaxDB = softenTone ? Self.harshestDB : 0
        s.softerDB = max(0, harshness - 0.5) * 2 * Self.softestDB
        s.presenceDB = clarity * Self.clearestDB
        s.airDB = clarity * Self.airiestDB
        return s
    }
}

// MARK: - The everyday sliders

extension CleanOptions {
    /// Most a voice measured to be harsh is softened with `softenTone` on.
    static let harshestDB = 8.0
    /// Off every voice's 3–6 kHz with `harshness` all the way up.
    static let softestDB = 5.0
    /// The lifts near 2.5 and 7 kHz with `clarity` all the way up: together
    /// they raise everything from 2 to 8 kHz by about the same.
    static let clearestDB = 3.0
    static let airiestDB = 4.0
    /// How far below the voice's usual level evening out starts at its
    /// strongest. Any further mostly brings up the pauses.
    static let furthestReachDB = 10.0

    /// Off the voice's lows with Bass all the way down.
    static let leanestDB = 10.0
    /// On the voice's lows with Bass all the way up. Small, because more
    /// soon booms, and there's only so much room under the loudest words.
    static let fullestDB = 4.0

    /// The detailed settings a place on the Tone slider stands for. The
    /// middle leaves the voice as it was recorded.
    static func details(forTone tone: Double) -> (harshness: Double, esses: Double, clarity: Double) {
        let softer = max(0, -tone), crisper = max(0, tone)
        return (0.5 + 0.5 * softer, 0.75 * softer, crisper)
    }

    /// Moves the Tone slider. "S" sounds move with it, unless they were set
    /// by themselves.
    public mutating func setTone(_ value: Double) {
        let follows = !essesAreSeparate
        tone = min(max(value, -1), 1)
        let own = Self.details(forTone: tone)
        (harshness, clarity) = (own.harshness, own.clarity)
        if follows { esses = own.esses }
    }

    /// The "s" amount Tone would give.
    public var essesForTone: Double { Self.details(forTone: tone).esses }

    /// True for settings from when harshness and clarity had sliders of
    /// their own, where they aren't what Tone says. Moving Tone ends it.
    public var toneIsAdjusted: Bool {
        let own = Self.details(forTone: tone)
        return abs(harshness - own.harshness) > 0.005 || abs(clarity - own.clarity) > 0.005
    }

    /// The Background slider: the level noise is left at, in dB. Room echo
    /// moves with it, unless it was set by itself.
    public var backgroundDB: Double {
        get { mix.noise.levelDB }
        set {
            mix.setLevel(newValue, for: .noise)
            if !echoIsSeparate { mix.setLevel(newValue, for: .echo) }
        }
    }

    /// The level room echo is left at, in dB. Set to what Background is at,
    /// it follows Background again.
    public var roomEchoDB: Double {
        get { mix.echo.levelDB }
        set {
            mix.setLevel(newValue, for: .echo)
            echoIsSeparate = abs(mix.echo.levelDB - mix.noise.levelDB) > 0.05
        }
    }

    /// The level noise alone is left at, for assistants.
    public var noiseOnlyDB: Double {
        get { mix.noise.levelDB }
        set {
            mix.setLevel(newValue, for: .noise)
            echoIsSeparate = abs(mix.echo.levelDB - mix.noise.levelDB) > 0.05
        }
    }

    /// What was set apart from the sliders, by an assistant or in an
    /// older version, in plain words. Empty when the rest is automatic.
    public var setByHand: [String] {
        var parts: [String] = []
        if style == .natural { parts.append("fast cleaning") }
        if echoIsSeparate { parts.append("room echo") }
        if reduceBoom != .off { parts.append("boom") }
        if toneIsAdjusted { parts.append("voice tone") }
        if essesAreSeparate { parts.append("\u{201C}s\u{201D} sounds") }
        if softenTone { parts.append("harshness") }
        if !softenBreaths { parts.append("breaths") }
        if mix.voice.levelDB != 0 { parts.append("voice level") }
        if loudness != .standard { parts.append("loudness") }
        return parts
    }

    /// The sliders as they are, and everything else automatic. Mouth
    /// clicks stay as they are too: those are part of Tidy Up.
    public var automatic: CleanOptions {
        var new = startingPoint
        new.removeClicks = removeClicks
        return new
    }

    /// What a new recording starts with after this one: the sliders.
    public var startingPoint: CleanOptions {
        var new = CleanOptions()
        new.style = .clean
        new.setTone(tone)
        new.bass = bass
        new.evenness = evenness
        new.backgroundDB = backgroundDB
        return new
    }

    /// Where the Noise and echo slider is, in a word or two.
    public var backgroundText: String {
        switch -backgroundDB {
        case ..<0.5: "Left in"
        case ..<15: "Quieter"
        case ..<40: "Mostly gone"
        case ..<(-Mix.offDB): "Nearly gone"
        default: "Gone"
        }
    }

    /// Where the Treble slider is, in a word or two.
    public var trebleText: String { Self.amountText(tone) }

    /// Where the Bass slider is, in a word or two.
    public var bassText: String { Self.amountText(bass) }

    private static func amountText(_ value: Double) -> String {
        let size = abs(value)
        if size < 0.05 { return "As recorded" }
        let word = value < 0 ? "less" : "more"
        return size < 0.4 ? "A little \(word)" : size < 0.8 ? word.capitalized : "Much \(word)"
    }

    /// Where the Even out volume slider is, in a word or two.
    public var evennessText: String {
        switch strength {
        case .off: "Off"
        case .light: "A little"
        case .medium: "Medium"
        case .strong: "Strong"
        }
    }

    /// The same settings made with another quality.
    public func with(style: Style) -> CleanOptions {
        var copy = self
        copy.style = style
        return copy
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
