import Foundation

/// The "Natural" style: filters only, nothing that can change a word.
///
/// In order: high-pass, de-plosive, de-boom (static cut plus a dynamic
/// low-mid band), compression, split-band de-ess, harshness, presence lift,
/// then loudness to the target with a true-peak limit.
///
/// By default everything between the de-plosive and the loudness is off, so
/// the voice keeps the tone it was recorded with. That's what DaVinci
/// Resolve's Voice Isolation does, and what the defaults were matched to:
/// the boom cut, compression, de-esser and harshness cut together took the
/// body out of a voice (January 2027, docs/PLAN.md).
///
/// Thresholds are set relative to the speech itself: the take is first
/// brought to a working level of −23 LUFS, and each dynamic stage measures
/// its own band over the parts where someone is speaking.
public enum NaturalChain {
    /// Goes up when the same settings start to sound different, so copies
    /// made before are made again. 2: the boom cut follows the voice.
    /// 3: how far it goes does too. 4: short spikes no longer hold it down.
    /// 5: click removal, and cuts before loudness. 6: breaths go completely.
    /// 7: breaths between phrases are turned down. 8: the voice's own tone
    /// is kept. 9: more treble reaches higher, and evening out goes further.
    public static let version = 9

    public struct Settings: Sendable, Equatable, Codable {
        public var highPassHz: Double = 80
        public var deplosive = true
        /// Works out how far to cut a boom from the recording, in place of
        /// the three amounts below (see `Boom.automatic`).
        public var automaticBoom = false
        /// Most the cut where the voice booms may take, in dB; how much
        /// depends on the recording (see `Boom`). 0 turns it off.
        public var boomCutDB: Double = 0
        /// Taken off past the level of a typical voice; negative leaves some.
        public var boomFurtherDB: Double = 0
        /// Most a second cut in the same place may take off the boomiest
        /// moments, in dB. 0 turns it off.
        public var dynamicBoomMaxDB: Double = 0
        /// The Bass slider, in dB: below 0 turns the voice's lows down where
        /// they stand out most, above 0 lifts them. 0 leaves them alone.
        public var bassDB: Double = 0
        /// 1 turns compression off.
        public var compressionRatio: Double = 1
        /// How far below the voice's usual level compression starts, in dB.
        /// 0 only catches the loudest words; more brings the rest together.
        public var compressionReachDB: Double = 0
        /// Most the de-esser may cut, in dB. 0 turns it off.
        public var deEssMaxDB: Double = 0
        /// How far above the voice's usual "s" level the de-esser starts
        /// working; lower catches more.
        public var deEssOffsetDB: Double = 5
        /// Most a sharp, harsh tone (3–6 kHz) may be turned down, in dB; how
        /// much depends on the recording. 0 turns it off.
        public var harshMaxDB: Double = 0
        /// Taken off 3–6 kHz on top of that, whatever the voice is like.
        public var softerDB: Double = 0
        /// Lift near 2.5 kHz, in dB. 0 turns it off.
        public var presenceDB: Double = 0
        /// Lift near 7 kHz, in dB. 0 turns it off.
        public var airDB: Double = 0
        public var targetLUFS: Double = -16
        public var truePeakCeilingDB: Double = -1
        /// Never raise the take by more than this, so a near-silent take
        /// doesn't turn into loud hiss.
        public var maxGainDB: Double = 30
        /// Most noise removal may take away, in dB (0 turns it off). See
        /// `NoiseReduction` for the usual values.
        public var noiseReductionDB: Double = NoiseReduction.medium
        /// Most the final limiter may take off the loudest peaks, in dB.
        /// Past about 3 dB a speaking voice starts to sound crunchy, so a
        /// quiet take lands a little under the target instead.
        public var maxLimitingDB: Double = 3
        /// Most taken off a short spike before that, in dB, so a few of them
        /// don't keep the whole take quiet.
        public var maxSpikeDB: Double = 12
        /// Compression, de-essing and the loudness step. Off gives an
        /// "unmastered" clean for an editor: noise, boom and plosives are
        /// still removed, but dynamics and level are left to them. The take
        /// stays near the working level (−23 LUFS), lowered only if its
        /// peaks would pass the true-peak ceiling.
        public var mastering = true
        /// Softens mouth clicks after noise removal (see `Declick`).
        public var declick = false
        /// Most a breath between phrases is turned down, in dB (see
        /// `Breaths`). Only after noise removal, which leaves breaths the
        /// loudest thing between words. 0 turns it off.
        public var breathCutDB: Double = Breaths.usualCutDB

        public init() {}

        public init(from decoder: any Decoder) throws {
            // Settings saved before a field existed decode with its default.
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let d = Settings()
            highPassHz = try c.decodeIfPresent(Double.self, forKey: .highPassHz) ?? d.highPassHz
            deplosive = try c.decodeIfPresent(Bool.self, forKey: .deplosive) ?? d.deplosive
            // Settings saved before this existed had their own amounts.
            automaticBoom = try c.decodeIfPresent(Bool.self, forKey: .automaticBoom) ?? false
            boomCutDB = try c.decodeIfPresent(Double.self, forKey: .boomCutDB) ?? d.boomCutDB
            boomFurtherDB = try c.decodeIfPresent(Double.self, forKey: .boomFurtherDB) ?? d.boomFurtherDB
            dynamicBoomMaxDB = try c.decodeIfPresent(Double.self, forKey: .dynamicBoomMaxDB) ?? d.dynamicBoomMaxDB
            bassDB = try c.decodeIfPresent(Double.self, forKey: .bassDB) ?? d.bassDB
            compressionRatio = try c.decodeIfPresent(Double.self, forKey: .compressionRatio) ?? d.compressionRatio
            compressionReachDB = try c.decodeIfPresent(Double.self, forKey: .compressionReachDB) ?? d.compressionReachDB
            deEssMaxDB = try c.decodeIfPresent(Double.self, forKey: .deEssMaxDB) ?? d.deEssMaxDB
            deEssOffsetDB = try c.decodeIfPresent(Double.self, forKey: .deEssOffsetDB) ?? d.deEssOffsetDB
            // Settings saved before this existed were made without it.
            harshMaxDB = try c.decodeIfPresent(Double.self, forKey: .harshMaxDB) ?? 0
            softerDB = try c.decodeIfPresent(Double.self, forKey: .softerDB) ?? d.softerDB
            presenceDB = try c.decodeIfPresent(Double.self, forKey: .presenceDB) ?? d.presenceDB
            airDB = try c.decodeIfPresent(Double.self, forKey: .airDB) ?? d.airDB
            targetLUFS = try c.decodeIfPresent(Double.self, forKey: .targetLUFS) ?? d.targetLUFS
            truePeakCeilingDB = try c.decodeIfPresent(Double.self, forKey: .truePeakCeilingDB) ?? d.truePeakCeilingDB
            maxGainDB = try c.decodeIfPresent(Double.self, forKey: .maxGainDB) ?? d.maxGainDB
            noiseReductionDB = try c.decodeIfPresent(Double.self, forKey: .noiseReductionDB) ?? d.noiseReductionDB
            maxLimitingDB = try c.decodeIfPresent(Double.self, forKey: .maxLimitingDB) ?? d.maxLimitingDB
            maxSpikeDB = try c.decodeIfPresent(Double.self, forKey: .maxSpikeDB) ?? d.maxSpikeDB
            mastering = try c.decodeIfPresent(Bool.self, forKey: .mastering) ?? d.mastering
            declick = try c.decodeIfPresent(Bool.self, forKey: .declick) ?? d.declick
            // Settings saved before this existed were made without it.
            breathCutDB = try c.decodeIfPresent(Double.self, forKey: .breathCutDB) ?? 0
        }
    }

    public struct Report: Sendable, Codable, Equatable {
        public var inputLUFS: Double
        public var outputLUFS: Double
        public var outputTruePeakDB: Double
        /// Total gain applied, in dB.
        public var gainDB: Double
        /// Most the final limiter took off a peak, in dB.
        public var limitedDB: Double
        /// True if noise removal ran.
        public var denoised: Bool = false
        /// The room tone's level in the result's terms (dBFS at the final
        /// gain), before and after noise removal. Nil without noise removal
        /// or without at least a second of room tone.
        public var roomToneBeforeDB: Double?
        public var roomToneAfterDB: Double?
        /// Where the voice boomed and how much was cut there. Nil if nothing was.
        public var boomHz: Double?
        public var boomCutDB: Double?
        /// The middle of what the Bass slider turned up or down. Nil if it
        /// was left alone.
        public var bassHz: Double?
        /// How much a harsh voice was turned down, leaving out what Tone
        /// took. Nil if it wasn't harsh.
        public var harshCutDB: Double?
        /// Mouth clicks heard in the voice, softened or not.
        public var clicks: Int?
        /// Breaths turned down. Nil if they weren't looked for.
        public var breaths: Int?
        /// False if the target couldn't be reached within `maxGainDB` and
        /// `maxLimitingDB` (a very quiet or very peaky take).
        public var reachedTarget: Bool
    }

    /// Attenuation limits for noise removal, in dB.
    public enum NoiseReduction {
        public static let off = 0.0
        public static let low = 12.0
        public static let medium = 24.0
        /// As much as the network removes.
        public static let high = 100.0
    }

    /// How far below the body of a voice (0.5–2 kHz) its 3–6 kHz should be, in
    /// dB. Eight voices measured −7 to −16, most near −12; a bright microphone
    /// puts it higher.
    static let usualBrightnessDB = -12.0

    /// How much brighter than usual the voice is, in dB; negative if it's darker.
    static func excessBrightness(_ x: [Float], at speech: Loudness.Measurement, sampleRate: Double) -> Double? {
        guard sampleRate > 16_000, !speech.activeBlockStarts.isEmpty else { return nil }
        func level(from low: Double, to high: Double) -> Double {
            var band = x
            // Fourth-order Butterworth edges.
            var filters = FilterCascade([0.541_196, 1.306_563].flatMap { q in
                [Biquad.highPass(frequency: low, q: q, sampleRate: sampleRate), Biquad.lowPass(frequency: high, q: q, sampleRate: sampleRate)]
            })
            filters.process(&band)
            return Loudness.levelDB(band, blockStarts: speech.activeBlockStarts, blockLength: speech.blockLength)
        }
        let excess = level(from: 3_000, to: 6_000) - level(from: 500, to: 2_000) - usualBrightnessDB
        return excess.isFinite ? excess : nil
    }

    /// Turns down 3–6 kHz until the voice is no brighter than usual, by at
    /// most `most` dB, and by `further` dB after that. With nothing further, a
    /// voice that isn't bright is left exactly as it was.
    /// Gives back how much of that was for being harsh; nil if it wasn't.
    @discardableResult
    static func soften(_ x: inout [Float], at speech: Loudness.Measurement, sampleRate: Double, atMost most: Double, further: Double = 0) -> Double? {
        guard let excess = excessBrightness(x, at: speech, sampleRate: sampleRate), excess > 0.5 || further > 0 else { return nil }
        let wanted = min(max(0, excess), most) + further
        var cut = wanted, result = x
        // The filter takes a little less off the band than its peak, so
        // measure what it did and make up the rest.
        for _ in 0..<3 {
            result = x
            var harsh = Biquad.peaking(frequency: 4_400, q: 0.8, gainDB: -cut, sampleRate: sampleRate)
            harsh.process(&result)
            var edge = Biquad.peaking(frequency: 2_700, q: 1.2, gainDB: -cut * 0.35, sampleRate: sampleRate)
            edge.process(&result)
            guard let after = excessBrightness(result, at: speech, sampleRate: sampleRate) else { break }
            let missing = wanted - (excess - after)
            guard abs(missing) > 0.25 else { break }
            cut = min(max(0, cut + missing), wanted * 1.5)
        }
        x = result
        return excess > 0.5 && most > 0 ? min(excess, most) : nil
    }

    /// RMS level of the room tone in `x[0..<end]`, leaving out its first and
    /// last quarter second (the recording starting, the speaker drawing breath).
    static func roomToneLevel(_ x: [Float], end: Int, sampleRate: Double) -> Double? {
        let margin = Int(0.25 * sampleRate)
        guard end - 2 * margin >= Int(0.5 * sampleRate) else { return nil }
        var sum = 0.0
        for i in margin..<(end - margin) { sum += Double(x[i]) * Double(x[i]) }
        return 10 * log10(max(sum / Double(end - 2 * margin), 1e-20))
    }

    /// Working level for the dynamics stages.
    static let workingLUFS = -23.0

    /// Removes noise from 48 kHz audio, keeping at most `attenuationLimitDB`
    /// of reduction. The result must be the same length and time-aligned.
    public typealias Denoiser = @Sendable (_ samples: [Float], _ attenuationLimitDB: Double) throws -> [Float]

    /// Edits the audio after noise removal (one-off sounds, see
    /// `SoundRemoval`): gets it with its room tone first, the audio before
    /// noise removal, and where the voice starts. Must keep the length.
    public typealias Editor = @Sendable (_ denoised: [Float], _ original: [Float], _ voiceStart: Int) throws -> [Float]

    /// Cleans `input` from `startFrame` on (the room tone before it is left
    /// out of the result). The input is not modified.
    ///
    /// Noise removal runs only when `denoiser` is given, the sample rate is
    /// 48 kHz and `settings.noiseReductionDB` is above zero. It runs on the
    /// whole take, room tone included, so the room tone shows how much noise
    /// is left.
    public static func render(
        _ input: [Float],
        sampleRate: Double,
        startFrame: Int = 0,
        settings: Settings = Settings(),
        denoiser: Denoiser? = nil,
        editor: Editor? = nil
    ) throws -> (samples: [Float], report: Report) {
        let prepared = prepare(input, sampleRate: sampleRate, startFrame: startFrame, settings: settings)
        return try render(prepared, settings: settings, denoiser: denoiser, editor: editor)
    }

    /// The input brought to the working level and high-passed, ready for
    /// the denoiser. Depends only on the input, its start and the
    /// high-pass and gain-limit settings, so it can be kept while other
    /// settings change.
    public struct Prepared: Sendable {
        public let sampleRate: Double
        public let start: Int
        public let inputLUFS: Double
        public let gainDB: Double
        /// Nil when the speech is silent: the chain then leaves it alone.
        public let samples: [Float]?
        let rest: [Float]
        let highPassHz: Double
        let maxGainDB: Double

        /// True if `settings` would prepare the input the same way.
        public func matches(_ settings: Settings) -> Bool {
            settings.highPassHz == highPassHz && settings.maxGainDB == maxGainDB
        }
    }

    public static func prepare(_ input: [Float], sampleRate: Double, startFrame: Int = 0, settings: Settings = Settings()) -> Prepared {
        // One sample that isn't a number would spread to everything after it.
        let input = input.allSatisfy(\.isFinite) ? input : input.map { $0.isFinite ? $0 : 0 }
        let start = min(max(0, startFrame), input.count)
        let rest = Array(input[start...])
        let inputLUFS = Loudness.integratedLUFS(rest, sampleRate: sampleRate)
        guard inputLUFS.isFinite else {
            return Prepared(sampleRate: sampleRate, start: start, inputLUFS: inputLUFS, gainDB: 0, samples: nil, rest: rest,
                            highPassHz: settings.highPassHz, maxGainDB: settings.maxGainDB)
        }
        let gainDB = min(workingLUFS - inputLUFS, settings.maxGainDB)
        var x = input
        prepare(&x, gainDB: gainDB, sampleRate: sampleRate, settings: settings)
        return Prepared(sampleRate: sampleRate, start: start, inputLUFS: inputLUFS, gainDB: gainDB, samples: x, rest: [],
                        highPassHz: settings.highPassHz, maxGainDB: settings.maxGainDB)
    }

    /// Cleans prepared input: everything after the high-pass. `keep`, in
    /// frames after the start, is the part to finish and return (a take's
    /// trim): the denoiser and editor still get the whole take, so a trim
    /// doesn't make them run again. `cuts`, in frames of that kept part, are
    /// taken out before the loudness is measured, so a loud moment that was
    /// cut doesn't keep the rest quiet.
    public static func render(
        _ prepared: Prepared,
        settings: Settings = Settings(),
        keep: Range<Int>? = nil,
        cuts: [Range<Int>] = [],
        denoiser: Denoiser? = nil,
        editor: Editor? = nil
    ) throws -> (samples: [Float], report: Report) {
        precondition(prepared.matches(settings), "prepared with other high-pass or gain settings")
        let sampleRate = prepared.sampleRate, start = prepared.start, inputLUFS = prepared.inputLUFS
        guard var x = prepared.samples else {
            let kept = keep.map { Array(prepared.rest[$0.clamped(to: 0..<prepared.rest.count)]) } ?? prepared.rest
            let rest = Cuts.apply(kept, removing: cuts, sampleRate: sampleRate)
            let report = Report(inputLUFS: inputLUFS, outputLUFS: inputLUFS, outputTruePeakDB: Loudness.truePeakDB(rest), gainDB: 0, limitedDB: 0, reachedTarget: false)
            return (rest, report)
        }
        let inputCount = x.count
        var totalGainDB = prepared.gainDB

        var roomToneBeforeDB: Double?
        var roomToneAfterDB: Double?
        var denoised = false
        if let denoiser, settings.noiseReductionDB > 0, sampleRate == DeepFilterNet.sampleRate {
            roomToneBeforeDB = roomToneLevel(x, end: start, sampleRate: sampleRate)
            x = try denoiser(x, settings.noiseReductionDB)
            precondition(x.count == inputCount, "the denoiser must keep the length")
            roomToneAfterDB = roomToneLevel(x, end: start, sampleRate: sampleRate)
            denoised = true
        }
        if let editor {
            x = try editor(x, prepared.samples ?? x, start)
            precondition(x.count == inputCount, "the editor must keep the length")
        }
        x.removeFirst(start)
        if let keep { x = Array(x[keep.clamped(to: 0..<x.count)]) }
        let clicks = Declick.process(&x, softens: settings.declick, sampleRate: sampleRate)
        // Before compression, which would bring them up.
        var breathCount: Int?
        if denoised, settings.mastering, settings.breathCutDB > 0 {
            let breaths = Breaths.find(in: x, sampleRate: sampleRate).filter { breath in !cuts.contains { $0.overlaps(breath.range) } }
            Breaths.soften(&x, breaths, by: settings.breathCutDB, sampleRate: sampleRate)
            breathCount = breaths.count
        }

        let speech = Loudness.measure(x, sampleRate: sampleRate)

        func relativeThreshold(_ filter: Biquad, offsetDB: Double) -> Double {
            var band = x
            var f = filter
            f.process(&band)
            return Loudness.levelDB(band, blockStarts: speech.activeBlockStarts, blockLength: speech.blockLength) + offsetDB
        }

        if settings.deplosive {
            let lows = Biquad.lowPass(frequency: 150, sampleRate: sampleRate)
            var stage = DynamicBand(
                band: lows, thresholdDB: relativeThreshold(lows, offsetDB: 8),
                ratio: 4, maxReductionDB: 12, attack: 0.0005, release: 0.06
            )
            stage.process(&x, sampleRate: sampleRate)
        }

        var boomHz: Double?, boomCutDB: Double?, harshCutDB: Double?
        var amount = (further: settings.boomFurtherDB, most: settings.boomCutDB, dynamic: settings.dynamicBoomMaxDB)
        let spectrum = settings.automaticBoom || amount.most > 0 ? Boom.spectrum(x, at: speech) : nil
        if settings.automaticBoom, let hump = spectrum.flatMap({ Boom.hump(in: $0, sampleRate: sampleRate) }) {
            amount = Boom.automatic(for: hump)
        }
        if let spectrum, var boom = Boom.cut(for: spectrum, sampleRate: sampleRate, atMost: amount.most, further: amount.further) {
            boom.filter.process(&x)
            boomHz = boom.hump.frequency
            boomCutDB = -boom.filter.magnitudeDB(at: boom.hump.frequency, sampleRate: sampleRate)
            if amount.dynamic > 0 {
                let lows = Biquad.bandPass(frequency: boom.hump.frequency, q: 1.4, sampleRate: sampleRate)
                var stage = DynamicBand(
                    band: lows, thresholdDB: relativeThreshold(lows, offsetDB: 3),
                    ratio: 3, maxReductionDB: amount.dynamic, attack: 0.005, release: 0.08
                )
                stage.process(&x, sampleRate: sampleRate)
            }
        }

        var bassHz: Double?
        if settings.bassDB != 0 {
            // Less comes off where this voice's lows are; more goes on in one
            // place, wide enough for any voice, so a boom isn't what's lifted.
            var place = Boom.warmth
            if settings.bassDB < 0, let hump = Boom.spectrum(x, at: speech).flatMap({ Boom.hump(in: $0, sampleRate: sampleRate) }) {
                place = hump.frequency
            }
            var bass = Biquad.peaking(frequency: place, q: 0.7, gainDB: settings.bassDB, sampleRate: sampleRate)
            bass.process(&x)
            bassHz = place
        }

        if settings.mastering, settings.compressionRatio > 1 {
            let level = Loudness.levelDB(x, blockStarts: speech.activeBlockStarts, blockLength: speech.blockLength)
            Compressor(thresholdDB: level + 2 - settings.compressionReachDB, ratio: settings.compressionRatio)
                .process(&x, sampleRate: sampleRate)
        }

        if settings.mastering, settings.deEssMaxDB > 0 {
            let sibilance = Biquad.bandPass(frequency: 6_800, q: 0.9, sampleRate: sampleRate)
            var stage = DynamicBand(
                band: sibilance, thresholdDB: relativeThreshold(sibilance, offsetDB: settings.deEssOffsetDB),
                ratio: 4, maxReductionDB: settings.deEssMaxDB, attack: 0.0005, release: 0.05
            )
            stage.process(&x, sampleRate: sampleRate)
        }

        if settings.mastering, settings.harshMaxDB > 0 || settings.softerDB > 0 {
            harshCutDB = soften(&x, at: speech, sampleRate: sampleRate, atMost: settings.harshMaxDB, further: settings.softerDB)
        }

        if settings.presenceDB != 0 {
            var lift = Biquad.peaking(frequency: 2_500, q: 0.8, gainDB: settings.presenceDB, sampleRate: sampleRate)
            lift.process(&x)
        }

        if settings.airDB != 0 {
            var lift = Biquad.peaking(frequency: 7_000, q: 0.7, gainDB: settings.airDB, sampleRate: sampleRate)
            lift.process(&x)
        }

        if !cuts.isEmpty { x = Cuts.apply(x, removing: cuts, sampleRate: sampleRate) }

        // Loudness, then the limiter.
        var reachedTarget = true
        var limitedDB = 0.0
        var stepDB = 0.0
        if !settings.mastering {
            // No loudness target: only keep the peaks under the ceiling.
            let peak = Loudness.truePeakDB(x)
            if peak.isFinite, peak > settings.truePeakCeilingDB {
                stepDB = settings.truePeakCeilingDB - peak
                scale(&x, byDB: stepDB)
            }
        } else {
            let step = LoudnessStep(
                targetLUFS: settings.targetLUFS, ceilingDB: settings.truePeakCeilingDB,
                maxGainDB: settings.maxGainDB - totalGainDB, maxLimitingDB: settings.maxLimitingDB, maxSpikeDB: settings.maxSpikeDB
            )
            let result = step.process(&x, sampleRate: sampleRate)
            (stepDB, limitedDB, reachedTarget) = (result.gainDB, result.limitedDB, result.reachedTarget)
        }
        totalGainDB += stepDB

        fade(&x, seconds: 0.01, sampleRate: sampleRate)

        let report = Report(
            inputLUFS: inputLUFS,
            outputLUFS: Loudness.integratedLUFS(x, sampleRate: sampleRate),
            outputTruePeakDB: Loudness.truePeakDB(x),
            gainDB: totalGainDB,
            limitedDB: limitedDB,
            denoised: denoised,
            roomToneBeforeDB: roomToneBeforeDB.map { $0 + stepDB },
            roomToneAfterDB: roomToneAfterDB.map { $0 + stepDB },
            boomHz: boomHz,
            boomCutDB: boomCutDB,
            bassHz: bassHz,
            harshCutDB: harshCutDB,
            clicks: clicks,
            breaths: breathCount,
            reachedTarget: reachedTarget
        )
        return (x, report)
    }

    /// The audio as the denoiser gets it: `input` brought to the working
    /// level and high-passed. Nil if the speech after `startFrame` is
    /// silent (the chain then leaves it alone).
    public static func denoiserInput(
        _ input: [Float], sampleRate: Double, startFrame: Int = 0, settings: Settings = Settings()
    ) -> [Float]? {
        prepare(input, sampleRate: sampleRate, startFrame: startFrame, settings: settings).samples
    }

    static func prepare(_ x: inout [Float], gainDB: Double, sampleRate: Double, settings: Settings) {
        scale(&x, byDB: gainDB)
        var highPass = FilterCascade.butterworthHighPass4(frequency: settings.highPassHz, sampleRate: sampleRate)
        highPass.process(&x)
    }

    static func scale(_ x: inout [Float], byDB db: Double) {
        let g = Float(linear(db))
        for i in x.indices { x[i] *= g }
    }

    /// Short fades so the cut after the room tone, and the end, don't click.
    static func fade(_ x: inout [Float], seconds: Double, sampleRate: Double) {
        let length = min(Int(seconds * sampleRate), x.count / 2)
        guard length > 0 else { return }
        for i in 0..<length {
            let g = Float(i) / Float(length)
            x[i] *= g
            x[x.count - 1 - i] *= g
        }
    }
}

extension NaturalChain.Report {
    public init(from decoder: any Decoder) throws {
        // Reports saved before a field existed decode with its default.
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            inputLUFS: try c.decode(Double.self, forKey: .inputLUFS),
            outputLUFS: try c.decode(Double.self, forKey: .outputLUFS),
            outputTruePeakDB: try c.decode(Double.self, forKey: .outputTruePeakDB),
            gainDB: try c.decode(Double.self, forKey: .gainDB),
            limitedDB: try c.decode(Double.self, forKey: .limitedDB),
            denoised: try c.decodeIfPresent(Bool.self, forKey: .denoised) ?? false,
            roomToneBeforeDB: try c.decodeIfPresent(Double.self, forKey: .roomToneBeforeDB),
            roomToneAfterDB: try c.decodeIfPresent(Double.self, forKey: .roomToneAfterDB),
            boomHz: try c.decodeIfPresent(Double.self, forKey: .boomHz),
            boomCutDB: try c.decodeIfPresent(Double.self, forKey: .boomCutDB),
            bassHz: try c.decodeIfPresent(Double.self, forKey: .bassHz),
            harshCutDB: try c.decodeIfPresent(Double.self, forKey: .harshCutDB),
            clicks: try c.decodeIfPresent(Int.self, forKey: .clicks),
            breaths: try c.decodeIfPresent(Int.self, forKey: .breaths),
            reachedTarget: try c.decode(Bool.self, forKey: .reachedTarget)
        )
    }
}
